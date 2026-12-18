import XCTest
@testable import Meridian

/// What each brush does to the surface, in numbers, and what the stroke options change.
final class SculptBrushTests: XCTestCase {
    private let up = V3(0, 1, 0)

    private func line(_ a: V3, _ b: V3, normal: V3 = V3(0, 1, 0), count: Int = 9) -> [BrushSample] {
        (0..<count).map { BrushSample(a + (b - a) * (Float($0) / Float(max(1, count - 1))), normal: normal) }
    }

    private func stroke(_ brush: SculptBrush, _ samples: [BrushSample], radius: Float = 0.25, strength: Float = 1,
                        _ change: (inout SculptStroke) -> Void = { _ in }) -> SculptStroke {
        var stroke = SculptStroke(brush, BrushStroke(samples: samples, radius: radius, strength: strength))
        change(&stroke)
        return stroke
    }

    private func sheet(_ n: Int = 64) throws -> Sculpt { try Sculpt(SculptFixtures.sheet(n)) }

    /// A sheet with gentle hills and hollows, about 0.03 high.
    private func rolling() throws -> Sculpt {
        var sculpt = try sheet()
        try sculpt.move(to: sculpt.positions.map { V3($0.x, 0.03 * sinf(18 * $0.x) * cosf(14 * $0.z), $0.z) })
        sculpt.keepForm()
        return sculpt
    }

    /// The vertex whose place in the start surface is nearest `p`.
    private func vertex(_ s: Sculpt, near p: V3) -> Int {
        (0..<s.vertexCount).min { length(s.position($0) - p) < length(s.position($1) - p) }!
    }

    private func moves(_ a: Sculpt, _ b: Sculpt) -> [V3] { zip(a.positions, b.positions).map { $1 - $0 } }

    // MARK: Brushes that add height

    func testDrawSharpIsNarrowerThanDrawAndBothCut() throws {
        let flat = try sheet(), path = line(V3(-0.6, 0, 0), V3(0.6, 0, 0))
        var wide = flat, narrow = flat, cut = flat
        try wide.apply(stroke(.draw, path))
        try narrow.apply(stroke(.drawSharp, path))
        try cut.apply(stroke(.drawSharp, path) { $0.invert = true })
        let crest = vertex(flat, near: .zero)
        // A long stroke reaches the brush's depth: half a radius for draw, four tenths for drawSharp.
        XCTAssertEqual(wide.position(crest).y, 0.125, accuracy: 0.006)
        XCTAssertEqual(narrow.position(crest).y, 0.1, accuracy: 0.006)
        XCTAssertEqual(cut.position(crest).y, -narrow.position(crest).y, accuracy: 1e-6)
        // Width of the ridge where it is half as high as its crest.
        func width(_ s: Sculpt) -> Float {
            let top = s.position(crest).y
            return 2 * (0..<s.vertexCount).filter { abs(flat.position($0).x) < 0.02 && s.position($0).y > top / 2 }.map { abs(flat.position($0).z) }.max()!
        }
        XCTAssertLessThan(width(narrow), 0.75 * width(wide))
        // Neither brush moves anything sideways on a flat sheet, or beyond its radius.
        for (v, d) in moves(flat, wide).enumerated() {
            XCTAssertEqual(d.x, 0, accuracy: 1e-6)
            XCTAssertEqual(d.z, 0, accuracy: 1e-6)
            if abs(flat.position(v).z) > 0.26 { XCTAssertEqual(d, .zero) }
        }
        SculptFixtures.assertSound(narrow)
    }

    func testClayBuildsAFlatTopAndGoesOnBuilding() throws {
        let ground = try rolling(), path = line(V3(-0.6, 0, 0), V3(0.6, 0, 0))
        var once = ground, twice = ground
        try once.apply(stroke(.clay, path))
        try twice.apply(stroke(.clay, path + path.reversed()))
        // Along the middle of the stroke the hills and hollows are gone: clay fills to a plane.
        let middle = (0..<ground.vertexCount).filter { abs(ground.position($0).z) < 0.06 && abs(ground.position($0).x) < 0.4 }
        func spread(_ s: Sculpt) -> Float {
            let heights = middle.map { s.position($0).y }
            return heights.max()! - heights.min()!
        }
        XCTAssertGreaterThan(spread(ground), 0.05)
        XCTAssertLessThan(spread(once), 0.7 * spread(ground))
        // Hollows rise more than hills do.
        let hollow = middle.min { ground.position($0).y < ground.position($1).y }!, hill = middle.max { ground.position($0).y < ground.position($1).y }!
        XCTAssertGreaterThan(once.position(hollow).y - ground.position(hollow).y, once.position(hill).y - ground.position(hill).y + 0.02)
        XCTAssertGreaterThanOrEqual(once.position(hill).y, ground.position(hill).y - 1e-5)
        // Going over it again adds another layer, unlike draw.
        let mean = { (s: Sculpt) in middle.map { s.position($0).y }.reduce(0, +) / Float(middle.count) }
        XCTAssertGreaterThan(mean(twice), mean(once) + 0.02)
        var held = ground
        try held.apply(stroke(.clay, path + path.reversed()) { $0.accumulate = false })
        XCTAssertLessThan(mean(held), mean(twice) - 0.015)

        // Strips have a square tip: across the stroke the edge is steeper than clay's round one.
        var strips = try sheet(), round = try sheet()
        try strips.apply(stroke(.clayStrips, path))
        try round.apply(stroke(.clay, path))
        let flat = try sheet()
        func share(_ s: Sculpt, at z: Float) -> Float {
            s.position(vertex(flat, near: V3(0, 0, z))).y / s.position(vertex(flat, near: .zero)).y
        }
        XCTAssertGreaterThan(share(strips, at: 0.15), 0.9)
        XCTAssertLessThan(share(round, at: 0.15), 0.75)
        XCTAssertEqual(share(strips, at: 0.3), 0, accuracy: 1e-6)
        // Clay goes straight up from flat ground: riding its own ramp does not carry it along the stroke.
        for built in [strips, round] {
            for (v, d) in moves(flat, built).enumerated() where abs(flat.position(v).x) < 0.4 {
                XCTAssertEqual(d.x, 0, accuracy: 1e-4)
                XCTAssertEqual(d.z, 0, accuracy: 1e-4)
            }
        }
        XCTAssertGreaterThan(round.position(vertex(flat, near: .zero)).y, 0.06)
    }

    func testLayerStopsAtOneHeight() throws {
        let flat = try sheet()
        // A path that doubles back over itself three times.
        let path = line(V3(-0.5, 0, 0), V3(0.5, 0, 0)) + line(V3(0.5, 0, 0.05), V3(-0.5, 0, 0.05)) + line(V3(-0.5, 0, 0), V3(0.5, 0, 0))
        var layered = flat, halved = flat
        try layered.apply(stroke(.layer, path))
        try halved.apply(stroke(.layer, path, strength: 0.5))
        let top = layered.positions.map(\.y).max()!
        XCTAssertEqual(top, 0.25 * 0.25, accuracy: 0.001)
        XCTAssertEqual(halved.positions.map(\.y).max()!, 0.5 * top, accuracy: 0.001)
        // The top is flat: everything well inside the brush sits at that height.
        let inside = (0..<flat.vertexCount).filter { abs(flat.position($0).z - 0.025) < 0.08 && abs(flat.position($0).x) < 0.45 }
        XCTAssertGreaterThan(inside.count, 100)
        for v in inside { XCTAssertEqual(layered.position(v).y, top, accuracy: 0.004) }
        // A second stroke starts a second layer.
        var again = layered
        try again.apply(stroke(.layer, path))
        XCTAssertEqual(again.positions.map(\.y).max()!, 2 * top, accuracy: 0.004)
    }

    func testInflateFollowsNormalsAndBlobSwellsRound() throws {
        let ball = try Sculpt(SculptFixtures.ball(48))
        let path = SculptFixtures.arc(V3(0, 1, 0), V3(1, 0, 0), from: -0.4, to: 0.4)
        var inflated = ball, swollen = ball, gathered = ball
        try inflated.apply(stroke(.inflate, path))
        try swollen.apply(stroke(.blob, path))
        try gathered.apply(stroke(.blob, path) { $0.pinch = 1 })
        let crest = vertex(ball, near: V3(0, 1, 0))
        XCTAssertEqual(length(inflated.position(crest)), 1.125, accuracy: 0.008)
        XCTAssertEqual(length(swollen.position(crest)), 1.125, accuracy: 0.008)
        // Every vertex went straight out along its own normal, which on a ball is its direction from the middle.
        for (v, d) in moves(ball, inflated).enumerated() where length(d) > 1e-4 {
            XCTAssertLessThan(length(cross(normalized(d), ball.normal(v))), 0.02)
            XCTAssertGreaterThan(dot(d, ball.normal(v)), 0)
        }
        // A blob pushes out from a point under the surface, so its shoulders bulge sideways where inflation only lifts.
        let shoulder = vertex(ball, near: normalized(V3(0, 1, 0.17)))
        XCTAssertGreaterThan(abs(swollen.position(shoulder).z), abs(inflated.position(shoulder).z) + 0.004)
        // With pinch the swelling also draws in toward the stroke.
        let side = vertex(ball, near: normalized(V3(0, 1, 0.15)))
        XCTAssertLessThan(abs(gathered.position(side).z), abs(swollen.position(side).z) - 0.005)
        var dented = ball
        try dented.apply(stroke(.inflate, path) { $0.invert = true })
        XCTAssertEqual(length(dented.position(crest)), 0.875, accuracy: 0.008)
        SculptFixtures.assertSound(gathered)
    }

    func testCreaseCutsAValleyAndPullsItsSidesIn() throws {
        let flat = try sheet(), path = line(V3(-0.6, 0, 0), V3(0.6, 0, 0))
        var valley = flat, plain = flat, ridge = flat
        try valley.apply(stroke(.crease, path))
        try plain.apply(stroke(.crease, path) { $0.pinch = 0 })
        try ridge.apply(stroke(.crease, path) { $0.invert = true })
        let bottom = vertex(flat, near: .zero), side = vertex(flat, near: V3(0, 0, 0.1))
        XCTAssertEqual(valley.position(bottom).y, -0.1, accuracy: 0.008)
        XCTAssertEqual(ridge.position(bottom).y, 0.1, accuracy: 0.008)
        // The sides come toward the stroke, a ridge's as much as a valley's; without pinch they stay.
        XCTAssertLessThan(valley.position(side).z, flat.position(side).z - 0.01)
        XCTAssertEqual(ridge.position(side).z, valley.position(side).z, accuracy: 1e-5)
        XCTAssertEqual(plain.position(side).z, flat.position(side).z, accuracy: 1e-6)
        // The valley is sharp: halfway out it has lost far more than half its depth.
        XCTAssertGreaterThan(plain.position(vertex(flat, near: V3(0, 0, 0.125))).y, 0.3 * plain.position(bottom).y)
        SculptFixtures.assertSound(valley)
    }

    // MARK: Brushes that level

    func testSmoothCalmsOnlyWhatIsUnderIt() throws {
        var rough = try Sculpt(SculptFixtures.ball(48))
        try rough.apply(SculptFilter(.noise, distance: 0.03, size: 0.08, seed: 9))
        var smoothed = rough
        let path = SculptFixtures.arc(V3(0, 1, 0), V3(1, 0, 0), from: -0.3, to: 0.3)
        try smoothed.apply(stroke(.smooth, path + path.reversed(), radius: 0.3))
        let under = (0..<rough.vertexCount).filter { rough.position($0).y > 0.97 && abs(rough.position($0).x) < 0.2 }
        // How far vertices stand from the middle of their neighbors, on average.
        func bumps(_ s: Sculpt, _ list: [Int]) -> Float {
            list.map { v in length(s.position(v) - s.view.average(v)) }.reduce(0, +) / Float(list.count)
        }
        XCTAssertLessThan(bumps(smoothed, under), 0.4 * bumps(rough, under))
        for v in 0..<rough.vertexCount where rough.position(v).y < 0.5 { XCTAssertEqual(smoothed.position(v), rough.position(v)) }
        // Half the strength does less.
        var gentle = rough
        try gentle.apply(stroke(.smooth, path + path.reversed(), radius: 0.3, strength: 0.3))
        XCTAssertGreaterThan(bumps(gentle, under), bumps(smoothed, under) * 1.2)
        XCTAssertLessThan(bumps(gentle, under), bumps(rough, under))
    }

    func testFlattenFillAndScrapeMoveTowardThePlaneFromTheirOwnSides() throws {
        let ground = try rolling(), path = line(V3(-0.5, 0, 0), V3(0.5, 0, 0))
        var flat = ground, filled = ground, scraped = ground
        try flat.apply(stroke(.flatten, path + path.reversed(), radius: 0.3))
        try filled.apply(stroke(.fill, path + path.reversed(), radius: 0.3))
        try scraped.apply(stroke(.scrape, path + path.reversed(), radius: 0.3))
        let under = (0..<ground.vertexCount).filter { abs(ground.position($0).z) < 0.1 && abs(ground.position($0).x) < 0.4 }
        func spread(_ s: Sculpt) -> Float { under.map { s.position($0).y }.max()! - under.map { s.position($0).y }.min()! }
        XCTAssertLessThan(spread(flat), 0.35 * spread(ground))
        var raised = 0, lowered = 0
        for v in 0..<ground.vertexCount {
            let before = ground.position(v).y
            // Fill never lowers and scrape never raises.
            XCTAssertGreaterThanOrEqual(filled.position(v).y, before - 1e-5)
            XCTAssertLessThanOrEqual(scraped.position(v).y, before + 1e-5)
            if filled.position(v).y > before + 0.005 { raised += 1 }
            if scraped.position(v).y < before - 0.005 { lowered += 1 }
        }
        XCTAssertGreaterThan(raised, 100)
        XCTAssertGreaterThan(lowered, 100)
        // Fill lifts the hollows to about where flatten puts them, and leaves the hills; scrape the reverse.
        let hollow = under.min { ground.position($0).y < ground.position($1).y }!, hill = under.max { ground.position($0).y < ground.position($1).y }!
        XCTAssertGreaterThan(filled.position(hollow).y, ground.position(hollow).y + 0.015)
        XCTAssertEqual(filled.position(hill).y, ground.position(hill).y, accuracy: 1e-5)
        XCTAssertLessThan(scraped.position(hill).y, ground.position(hill).y - 0.015)
        XCTAssertEqual(scraped.position(hollow).y, ground.position(hollow).y, accuracy: 1e-5)
        // Depth lowers the plane into the surface.
        var deep = ground
        try deep.apply(stroke(.flatten, path + path.reversed(), radius: 0.3) { $0.depth = 0.2 })
        let mean = { (s: Sculpt) in under.map { s.position($0).y }.reduce(0, +) / Float(under.count) }
        XCTAssertLessThan(mean(deep), mean(flat) - 0.03)
    }

    // MARK: Brushes that move along the surface

    func testPinchGathersAndItsInverseSpreads() throws {
        let flat = try sheet(), path = line(V3(-0.6, 0, 0), V3(0.6, 0, 0))
        var pinched = flat, spread = flat
        try pinched.apply(stroke(.pinch, path))
        try spread.apply(stroke(.pinch, path) { $0.invert = true })
        var nearer = 0, farther = 0
        for v in 0..<flat.vertexCount where abs(flat.position(v).x) < 0.4 {
            let z = flat.position(v).z
            XCTAssertEqual(pinched.position(v).y, 0, accuracy: 1e-6)
            guard abs(z) > 0.01, abs(z) < 0.2 else { continue }
            if abs(pinched.position(v).z) < abs(z) - 0.005 { nearer += 1 }
            if abs(spread.position(v).z) > abs(z) + 0.005 { farther += 1 }
            XCTAssertLessThanOrEqual(abs(pinched.position(v).z), abs(z) + 1e-6)
            // It never crosses the stroke.
            XCTAssertGreaterThanOrEqual(pinched.position(v).z * z, 0)
        }
        XCTAssertGreaterThan(nearer, 150)
        XCTAssertGreaterThan(farther, 150)
        SculptFixtures.assertSound(pinched)
    }

    func testGrabMovesWhatItCaughtByTheTravel() throws {
        let ball = try Sculpt(SculptFixtures.ball(48))
        let from = V3(0, 1, 0), travel = V3(0.1, 0.2, 0)
        let path = (0...4).map { BrushSample(from + travel * (Float($0) / 4), normal: self.up) }
        var grabbed = ball, half = ball
        try grabbed.apply(stroke(.grab, path, radius: 0.4))
        try half.apply(stroke(.grab, path, radius: 0.4, strength: 0.5))
        let caught = vertex(ball, near: from)
        XCTAssertEqual(length(grabbed.position(caught) - ball.position(caught) - travel), 0, accuracy: 1e-4)
        XCTAssertEqual(length(half.position(caught) - ball.position(caught) - travel * 0.5), 0, accuracy: 1e-4)
        for (v, d) in moves(ball, grabbed).enumerated() {
            let distance = length(ball.position(v) - from)
            if distance > 0.4 { XCTAssertEqual(d, .zero) }
            // Everything caught moves the same way, less toward the rim.
            else if distance < 0.39 { XCTAssertGreaterThan(dot(d, travel), 0) }
            XCTAssertLessThanOrEqual(length(d), length(travel) + 1e-5)
        }
        // The path it took does not matter, only where it ended.
        var direct = ball, wandering = ball
        try direct.apply(stroke(.grab, [path[0], path[4]], radius: 0.4))
        try wandering.apply(stroke(.grab, [path[0], BrushSample(V3(0.5, 1.3, 0.2), normal: up), path[4]], radius: 0.4))
        XCTAssertEqual(direct, grabbed)
        XCTAssertEqual(wandering, grabbed)
    }

    func testElasticReachesWiderAndKeepsVolume() throws {
        let ball = try Sculpt(SculptFixtures.ball(48))
        let from = V3(0, 1, 0), travel = V3(0, 0.15, 0)
        let path = [BrushSample(from, normal: up), BrushSample(from + travel, normal: up)]
        var grabbed = ball, firm = ball, soft = ball
        try grabbed.apply(stroke(.grab, path, radius: 0.2))
        try firm.apply(stroke(.elastic, path, radius: 0.2))
        try soft.apply(stroke(.elastic, path, radius: 0.2) { $0.volume = 0 })
        let caught = vertex(ball, near: from)
        XCTAssertEqual(firm.position(caught).y - 1, 0.15, accuracy: 0.004)
        // It moves surface well outside the radius, fading to nothing at three radii.
        let outside = vertex(ball, near: normalized(V3(0.35, 1, 0)))
        XCTAssertEqual(grabbed.position(outside), ball.position(outside))
        XCTAssertGreaterThan(length(firm.position(outside) - ball.position(outside)), 0.004)
        for (v, d) in moves(ball, firm).enumerated() where length(ball.position(v) - from) > 0.6 { XCTAssertEqual(d, .zero) }
        // A solid that keeps its volume draws in around the pull; one that may squash only follows it.
        let gained = { (s: Sculpt) in s.volume - ball.volume }
        XCTAssertLessThan(gained(firm), 0.75 * gained(soft))
        XCTAssertGreaterThan(gained(soft), 0)
        let ring = vertex(ball, near: normalized(V3(0.3, 1, 0)))
        XCTAssertLessThan(length(firm.position(ring) - V3(0, firm.position(ring).y, 0)), length(soft.position(ring) - V3(0, soft.position(ring).y, 0)))
        SculptFixtures.assertSound(firm)
    }

    func testSnakeHookDrawsOutATail() throws {
        let ball = try Sculpt(SculptFixtures.ball(48))
        let path = line(V3(0, 1, 0), V3(0.3, 1.7, 0), normal: up, count: 15)
        var hooked = ball, grabbed = ball
        try hooked.apply(stroke(.snakeHook, path, radius: 0.2))
        try grabbed.apply(stroke(.grab, path, radius: 0.2))
        let tip = hooked.positions.max { $0.y < $1.y }!
        // The tip follows the brush most of the way and bends with the path.
        XCTAssertGreaterThan(tip.y, 1.5)
        XCTAssertGreaterThan(tip.x, 0.15)
        // The tail thins toward the tip: fewer vertices up high than a grab would carry.
        let high = { (s: Sculpt) in s.positions.filter { $0.y > 1.45 }.count }
        XCTAssertGreaterThan(high(hooked), 0)
        XCTAssertLessThan(high(hooked), high(grabbed) / 2)
        // With pinch the tail is thinner still: what was pulled out lies closer to the line of the pull.
        var thin = ball
        try thin.apply(stroke(.snakeHook, path, radius: 0.2) { $0.pinch = 1 })
        let axis = normalized(V3(0.3, 0.7, 0))
        func girth(_ s: Sculpt) -> Float {
            let pulled = s.positions.filter { $0.y > 1.08 }.map { $0 - V3(0, 1, 0) }
            return pulled.map { length($0 - axis * dot($0, axis)) }.reduce(0, +) / Float(max(1, pulled.count))
        }
        XCTAssertGreaterThan(thin.positions.filter { $0.y > 1.08 }.count, 5)
        XCTAssertLessThan(girth(thin), 0.8 * girth(hooked))
        SculptFixtures.assertSound(hooked)
    }

    func testNudgeAndThumbStayOnTheSurface() throws {
        let flat = try sheet()
        // The stroke lifts off the sheet on its way; neither brush follows it up.
        let path = (0...8).map { BrushSample(V3(-0.3 + 0.075 * Float($0), 0.02 * Float($0), 0), normal: self.up) }
        var nudged = flat, smeared = flat
        try nudged.apply(stroke(.nudge, path))
        try smeared.apply(stroke(.thumb, path))
        for (name, result) in [("nudge", nudged), ("thumb", smeared)] {
            var along: Float = 0
            for d in moves(flat, result) {
                XCTAssertEqual(d.y, 0, accuracy: 1e-6, name)
                XCTAssertEqual(d.z, 0, accuracy: 1e-5, name)
                XCTAssertGreaterThanOrEqual(d.x, -1e-6, name)
                along = max(along, d.x)
            }
            XCTAssertGreaterThan(along, 0.05, name)
            SculptFixtures.assertSound(result, name)
        }
        // Thumb moves what the first sample caught by the travel along the sheet; nudge pushes whatever it passes.
        let caught = vertex(flat, near: V3(-0.3, 0, 0)), later = vertex(flat, near: V3(0.25, 0, 0))
        XCTAssertEqual(smeared.position(caught).x - flat.position(caught).x, 0.6, accuracy: 0.01)
        XCTAssertEqual(smeared.position(later), flat.position(later))
        XCTAssertGreaterThan(nudged.position(later).x, flat.position(later).x + 0.01)
    }

    func testTwistTurnsByHowFarTheStrokeTravels() throws {
        let flat = try sheet(), radius: Float = 0.4
        let path = [BrushSample(.zero, normal: up), BrushSample(V3(radius, 0, 0), normal: up)]
        var turned = flat, back = flat, far = flat
        try turned.apply(stroke(.twist, path, radius: radius))
        try back.apply(stroke(.twist, path, radius: radius) { $0.invert = true })
        try far.apply(stroke(.twist, path, radius: radius) { $0.turn = 2 })
        // One radius of travel is one radian at the middle, counterclockwise seen from outside, and less by the falloff farther out.
        let v = vertex(flat, near: V3(0.0625, 0, 0)), p = flat.position(v)
        let share = BrushFalloff.smooth.weight(at: length(p) / radius)
        func angle(_ s: Sculpt) -> Float {
            let q = s.position(v)
            // Seen from +Y, counterclockwise takes +X toward -Z.
            return atan2f(-(p.x * q.z - p.z * q.x), p.x * q.x + p.z * q.z)
        }
        XCTAssertEqual(angle(turned), share, accuracy: 0.002)
        XCTAssertGreaterThan(share, 0.9)
        XCTAssertEqual(angle(back), -angle(turned), accuracy: 1e-4)
        XCTAssertEqual(angle(far), 2 * angle(turned), accuracy: 1e-3)
        for (i, d) in moves(flat, turned).enumerated() {
            XCTAssertEqual(d.y, 0, accuracy: 1e-6)
            // A turn keeps every vertex at its distance from the middle.
            XCTAssertEqual(length(turned.position(i)), length(flat.position(i)), accuracy: 1e-5)
            if length(flat.position(i)) > radius { XCTAssertEqual(d, .zero) }
        }
        SculptFixtures.assertSound(turned)
    }

    // MARK: Mask and restore

    func testMaskHoldsWhatItCoversAndRestoreGoesBack() throws {
        let flat = try sheet(), path = line(V3(-0.6, 0, 0), V3(0.6, 0, 0))
        var masked = flat
        let change = try masked.apply(stroke(.mask, line(V3(0, 0, -0.6), V3(0, 0, 0.6)), radius: 0.2) { $0.stroke.hardness = 0.8 })
        XCTAssertFalse(change.update.moved)
        XCTAssertEqual(masked.positions, flat.positions)
        let held = vertex(flat, near: .zero), free = vertex(flat, near: V3(0.4, 0, 0))
        XCTAssertEqual(masked.mask(held), 1)
        XCTAssertEqual(masked.mask(free), 0)
        // A draw stroke across the masked band leaves it where it was.
        var drawn = masked
        try drawn.apply(stroke(.draw, path))
        XCTAssertEqual(drawn.position(held), flat.position(held))
        XCTAssertEqual(drawn.position(free).y, 0.125, accuracy: 0.006)
        // Half a mask lets half the stroke through.
        var soft = flat
        try soft.setMasks([Float](repeating: 0.5, count: flat.vertexCount))
        try soft.apply(stroke(.draw, path))
        XCTAssertEqual(soft.position(free).y, 0.5 * drawn.position(free).y, accuracy: 0.002)
        // Erasing gives the surface back to the brush.
        var erased = masked
        try erased.apply(stroke(.mask, line(V3(0, 0, -0.6), V3(0, 0, 0.6)), radius: 0.3) { $0.invert = true; $0.stroke.hardness = 0.8 })
        XCTAssertEqual(erased.mask(held), 0)

        // Restore returns toward the saved base: the flat sheet, until the form is kept.
        var restored = drawn
        let over = line(V3(0.2, 0, 0), V3(0.6, 0, 0))
        try restored.apply(stroke(.restore, over + over.reversed()) { $0.stroke.hardness = 0.8 })
        XCTAssertEqual(restored.position(free).y, 0, accuracy: 0.002)
        XCTAssertEqual(restored.mask(held), 1, "restore leaves the mask alone")
        XCTAssertEqual(restored.position(vertex(flat, near: V3(-0.4, 0, 0))), drawn.position(vertex(flat, near: V3(-0.4, 0, 0))))
        var kept = drawn
        kept.keepForm()
        let none = try kept.apply(stroke(.restore, over))
        XCTAssertTrue(none.update.isEmpty)
        XCTAssertEqual(kept.positions, drawn.positions)
    }

    // MARK: Options

    func testFrontFacesOnlySparesTheBackOfAThinPart() throws {
        // A slab two hundredths thick: its underside is well within the brush.
        let slab = try SculptFixtures.ball(24, round: false)
        var thin = try Sculpt(PolyMesh(positions: slab.positions.map { V3($0.x, $0.y * 0.01, $0.z) }, faces: (0..<slab.faceCount).map { slab.faceVertices($0) }))
        thin.keepForm()
        let path = line(V3(-0.4, 0.01, 0), V3(0.4, 0.01, 0))
        var both = thin, front = thin
        try both.apply(stroke(.draw, path))
        try front.apply(stroke(.draw, path) { $0.frontOnly = true })
        let top = vertex(thin, near: V3(0, 0.01, 0)), bottom = vertex(thin, near: V3(0, -0.01, 0))
        XCTAssertGreaterThan(both.position(bottom).y, thin.position(bottom).y + 0.05)
        XCTAssertEqual(front.position(bottom), thin.position(bottom))
        XCTAssertEqual(front.position(top).y, both.position(top).y, accuracy: 1e-5)
        for v in 0..<thin.vertexCount where thin.normal(v).y < -0.5 { XCTAssertEqual(front.position(v), thin.position(v)) }
    }

    func testConnectedKeepsToWhatTheBrushTouches() throws {
        // Two balls a tenth apart; the brush on top of the lower one covers the bottom of the upper.
        let lower = try SculptFixtures.ball(24), upper = try SculptFixtures.ball(24, center: V3(0, 2.1, 0))
        let both = try PolyMesh(positions: lower.positions + upper.positions,
                                faces: (0..<lower.faceCount).map { lower.faceVertices($0) } + (0..<upper.faceCount).map { f in upper.faceVertices(f).map { $0 + lower.vertexCount } })
        let pair = try Sculpt(both)
        let path = [BrushSample(V3(0, 1, 0), normal: up), BrushSample(V3(0.05, 1, 0), normal: up), BrushSample(V3(0.1, 1, 0), normal: up)]
        var loose = pair, tied = pair
        try loose.apply(stroke(.inflate, path, radius: 0.4))
        try tied.apply(stroke(.inflate, path, radius: 0.4) { $0.connected = true })
        let above = (0..<pair.vertexCount).filter { pair.position($0).y > 1.05 }, below = (0..<pair.vertexCount).filter { pair.position($0).y <= 1.05 }
        XCTAssertGreaterThan(above.filter { loose.position($0) != pair.position($0) }.count, 10)
        XCTAssertEqual(above.filter { tied.position($0) != pair.position($0) }.count, 0)
        for v in below { XCTAssertEqual(tied.position(v), loose.position(v)) }
    }

    func testHoldingBordersAndKeepingToAGroup() throws {
        let flat = try sheet(32)
        let path = line(V3(-1, 0, -0.5), V3(-1, 0, 0.5))
        var open = flat, held = flat
        try open.apply(stroke(.draw, path))
        try held.apply(stroke(.draw, path) { $0.holdBorders = true })
        let border = (0..<flat.vertexCount).filter(flat.isBorder)
        XCTAssertGreaterThan(border.filter { open.position($0).y > 0.05 }.count, 10)
        for v in border { XCTAssertEqual(held.position(v), flat.position(v)) }
        XCTAssertGreaterThan(held.positions.map(\.y).max()!, 0.05)

        // Two groups side by side; the stroke starts in the left one and runs across both.
        var halves = flat
        try halves.setGroups((0..<flat.faceCount).map { f in flat.corners(f).allSatisfy { flat.position($0).x <= 0 } ? 1 : 2 })
        let across = line(V3(-0.4, 0, 0), V3(0.4, 0, 0))
        var kept = halves, free = halves
        try kept.apply(stroke(.draw, across) { $0.sameGroup = true })
        try free.apply(stroke(.draw, across))
        for v in 0..<flat.vertexCount {
            // The seam between the groups belongs to both, so it stays as the outline of the one being worked.
            if flat.position(v).x >= 0 { XCTAssertEqual(kept.position(v), flat.position(v)) }
            else if flat.position(v).x < -0.04 { XCTAssertEqual(kept.position(v).y, free.position(v).y, accuracy: 1e-6) }
        }
        XCTAssertGreaterThan(free.position(vertex(flat, near: V3(0.2, 0, 0))).y, 0.1)
    }

    func testAccumulateAndAutosmooth() throws {
        let flat = try sheet(), path = line(V3(-0.5, 0, 0), V3(0.5, 0, 0))
        var once = flat, back = flat, piled = flat
        try once.apply(stroke(.draw, path))
        try back.apply(stroke(.draw, path + path.reversed()))
        try piled.apply(stroke(.draw, path + path.reversed()) { $0.accumulate = true })
        let crest = vertex(flat, near: .zero)
        // Within one stroke, going back over the same place adds nothing unless asked to.
        XCTAssertEqual(back.position(crest).y, once.position(crest).y, accuracy: 0.002)
        XCTAssertEqual(piled.position(crest).y, 2 * once.position(crest).y, accuracy: 0.02)

        var rough = try Sculpt(SculptFixtures.ball(48))
        try rough.apply(SculptFilter(.noise, distance: 0.02, size: 0.06, seed: 4))
        let arc = SculptFixtures.arc(V3(0, 1, 0), V3(1, 0, 0), from: -0.3, to: 0.3)
        var plain = rough, calm = rough
        try plain.apply(stroke(.draw, arc, radius: 0.3))
        try calm.apply(stroke(.draw, arc, radius: 0.3) { $0.autosmooth = 1 })
        let under = (0..<rough.vertexCount).filter { rough.position($0).y > 0.97 && abs(rough.position($0).x) < 0.2 }
        func bumps(_ s: Sculpt) -> Float {
            under.map { v in length(s.position(v) - s.view.average(v)) }.reduce(0, +) / Float(under.count)
        }
        XCTAssertLessThan(bumps(calm), 0.6 * bumps(plain))
        // It still raised the surface.
        XCTAssertGreaterThan(length(calm.position(vertex(rough, near: V3(0, 1, 0)))), 1.1)
    }

    /// A stroke that does not build up is capped by the path it travelled, not by where its dabs landed, so the ridge
    /// is as high between two dabs as under one.
    func testARidgeIsEvenBetweenDabs() throws {
        let flat = try sheet(128), path = line(V3(-0.6, 0, 0), V3(0.6, 0, 0))
        let row = (0..<flat.vertexCount).filter { abs(flat.position($0).z) < 1e-4 && abs(flat.position($0).x) < 0.35 }
        XCTAssertGreaterThan(row.count, 40)
        for brush in [SculptBrush.draw, .drawSharp, .crease, .inflate, .blob] {
            for spacing in [Float(0.2), 0.5] {
                var made = flat
                try made.apply(stroke(brush, path, radius: 0.1) { $0.stroke.spacing = spacing })
                let heights = row.map { abs(made.position($0).y) }
                let low = heights.min()!, high = heights.max()!
                XCTAssertGreaterThan(low, 0.03, "\(brush) at spacing \(spacing)")
                // Dabs half a radius apart no longer add up evenly under a narrow tip; the cap keeps that within 1.5%.
                XCTAssertLessThan(high - low, (spacing > 0.2 ? 0.015 : 0.002) * high, "\(brush) at spacing \(spacing) ripples between \(low) and \(high)")
            }
        }
        // The mask brush paints an even band the same way.
        var held = flat
        try held.apply(stroke(.mask, path, radius: 0.1) { $0.stroke.spacing = 0.5 })
        let band = row.map { held.mask($0) }
        XCTAssertEqual(band.min()!, band.max()!, accuracy: 0.002)
        XCTAssertEqual(band.max()!, 1, accuracy: 0.002)
    }

    /// The copies of a mirrored stroke work one surface: where they overlap, cross or meet on the plane the result
    /// is what one stroke over the whole path would have made, with no seam.
    func testMirroredCopiesShareWhatTheyOverlap() throws {
        let flat = try sheet(128), mirror = BrushSymmetry(mirror: ["x"])
        let across = line(V3(-0.5, 0, 0.1), V3(0.5, 0, 0.1)), half = line(V3(-0.5, 0, 0.1), V3(0, 0, 0.1), count: 5)
        let middle = (0..<flat.vertexCount).filter { abs(flat.position($0).x) < 0.3 }
        for brush in [SculptBrush.draw, .drawSharp, .crease, .inflate, .blob, .layer, .clay] {
            var plain = flat, crossing = flat, meeting = flat
            try plain.apply(stroke(brush, across, radius: 0.1))
            try crossing.apply(stroke(brush, across, radius: 0.1) { $0.stroke.symmetry = mirror })
            try meeting.apply(stroke(brush, half, radius: 0.1) { $0.stroke.symmetry = mirror })
            let depth = SculptFixtures.largestMove(flat, plain)
            XCTAssertGreaterThan(depth, 0.02, "\(brush)")
            // Crossing the plane and coming back as its own mirror image adds nothing to the plain stroke.
            // Away from the ends, where the plain stroke stops a part of a dab short of its mirror image.
            let apart = middle.map { length(crossing.position($0) - plain.position($0)) }.max()!
            // Two halves that end on the plane join without a notch or a bump.
            let joined = middle.map { length(meeting.position($0) - plain.position($0)) }.max()!
            // Clay builds on what it finds under it, and finds its own image there: close, not the same.
            let near: Float = brush == .clay ? 0.35 : brush == .crease || brush == .blob ? 0.03 : 0.01
            XCTAssertLessThan(apart, near * depth, "\(brush) crossing the plane")
            XCTAssertLessThan(joined, max(near, 0.02) * depth, "\(brush) meeting on the plane")
        }
        // A stroke shorter than the brush is wide lies almost wholly on its own image, and so does a single dab on
        // the plane. Neither is worked twice.
        let short = line(V3(-0.03, 0, 0.1), V3(0.03, 0, 0.1), count: 3), dot = [BrushSample(V3(0, 0, 0.1), normal: up)]
        for brush in [SculptBrush.draw, .inflate, .crease] {
            for (path, what) in [(short, "short"), (dot, "dab")] {
                var plain = flat, doubled = flat
                try plain.apply(stroke(brush, path, radius: 0.1))
                try doubled.apply(stroke(brush, path, radius: 0.1) { $0.stroke.symmetry = mirror })
                let depth = SculptFixtures.largestMove(flat, plain)
                XCTAssertGreaterThan(depth, 0.005, "\(brush) \(what)")
                // A crease also gathers the surface toward its line, which a first dab does toward a point.
                let near: Float = brush == .crease ? 0.12 : 0.06
                XCTAssertLessThan(SculptFixtures.largestMove(plain, doubled), near * depth, "\(brush) \(what) across the plane")
            }
        }
    }

    func testAnAlphaShapesTheStamp() throws {
        let flat = try sheet()
        // White on the left half, black on the right.
        let halves = try Texture2D(width: 8, height: 8, pixels: (0..<64).map { $0 % 8 < 4 ? V4(1, 1, 1, 1) : V4(0, 0, 0, 1) })
        let maps = ["halves": halves]
        let dab = [BrushSample(.zero, normal: up)]
        func stamped(_ change: (inout SculptAlpha) -> Void = { _ in }, samples: [BrushSample]? = nil) throws -> Sculpt {
            var alpha = SculptAlpha(texture: "halves")
            change(&alpha)
            var result = flat
            try result.apply(stroke(.draw, samples ?? dab, radius: 0.4) { $0.alpha = alpha; $0.stroke.hardness = 0.99; $0.stroke.spacing = 1 }, alphas: maps)
            return result
        }
        let left = vertex(flat, near: V3(-0.2, 0, 0)), right = vertex(flat, near: V3(0.2, 0, 0))
        let near = vertex(flat, near: V3(0, 0, 0.2)), away = vertex(flat, near: V3(0, 0, -0.2))
        let plain = try stamped()
        XCTAssertGreaterThan(plain.position(left).y, 0.1)
        XCTAssertEqual(plain.position(right).y, 0, accuracy: 1e-4)
        // Half a turn swaps the sides; a quarter turn counterclockwise puts white toward +Z.
        let flipped = try stamped { $0.angle = .pi }
        XCTAssertEqual(flipped.position(right).y, plain.position(left).y, accuracy: 1e-3)
        XCTAssertEqual(flipped.position(left).y, 0, accuracy: 1e-4)
        let quarter = try stamped { $0.angle = .pi / 2 }
        XCTAssertGreaterThan(quarter.position(near).y, 0.1)
        XCTAssertEqual(quarter.position(away).y, 0, accuracy: 1e-4)
        // Following the stroke: the top of the picture points where the stroke goes, so its left is on the stroke's left.
        // The first dab has no direction yet and is stamped as a fixed one; it does not reach the points measured here.
        let toward = try stamped({ $0.rotation = .travel }, samples: line(V3(-0.6, 0, 0), V3(0.6, 0, 0)))
        XCTAssertGreaterThan(toward.position(vertex(flat, near: V3(0.3, 0, -0.2))).y, 0.1)
        XCTAssertEqual(toward.position(vertex(flat, near: V3(0.3, 0, 0.2))).y, 0, accuracy: 1e-4)
        // Random turns are the seed's: the same seed the same bytes, another seed another stamp.
        let a = try stamped { $0.rotation = .random; $0.seed = 3 }, b = try stamped { $0.rotation = .random; $0.seed = 3 }
        let c = try stamped { $0.rotation = .random; $0.seed = 4 }
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)
        // A middle gray of one half makes black push down as far as white pulls up.
        let both = try stamped { $0.middle = 0.5 }
        XCTAssertEqual(both.position(right).y, -both.position(left).y, accuracy: 1e-3)
        XCTAssertGreaterThan(both.position(left).y, 0.1)
        // Tiled, the picture repeats over the object instead of following the brush: stripes every half meter.
        let striped = try stamped({ $0.tile = 0.5 }, samples: line(V3(-0.6, 0, 0), V3(0.6, 0, 0)))
        for (i, x) in [Float(-0.5), -0.25, 0, 0.25].enumerated() {
            let height = striped.position(vertex(flat, near: V3(x + 0.125, 0, 0))).y
            if i % 2 == 0 { XCTAssertGreaterThan(height, 0.08, "\(x)") } else { XCTAssertEqual(height, 0, accuracy: 0.01, "\(x)") }
        }
        // The stroke names its texture; without it nothing happens.
        var untouched = flat
        XCTAssertThrowsError(try untouched.apply(stroke(.draw, dab) { $0.alpha = SculptAlpha(texture: "halves") })) {
            XCTAssertTrue("\($0)".contains("No texture named halves"), "\($0)")
        }
        XCTAssertEqual(untouched, flat)
    }

    // MARK: Sizes and edges of use

    func testTinyAndHugeObjectsSculptAlike() throws {
        // The same stroke on a ball a millimeter across, one of ten kilometers far from the origin, and the unit ball.
        func worked(_ radius: Float, _ center: V3, _ brush: SculptBrush) throws -> [V3] {
            // A sculpt numbers its vertices by where they lie, so results are compared in the order of the mesh they came from.
            var (ball, source) = try Sculpt.build(SculptFixtures.ball(24, radius: radius, center: center))
            let samples = SculptFixtures.arc(V3(0, 1, 0), V3(1, 0, 0), from: -0.4, to: 0.4).map {
                BrushSample(center + $0.position * radius, normal: $0.normal)
            }
            try ball.apply(SculptStroke(brush, BrushStroke(samples: samples, radius: 0.3 * radius, strength: 1), autosmooth: 0.3))
            SculptFixtures.assertSound(ball, "\(brush) at \(radius)")
            var result = [V3](repeating: .zero, count: ball.vertexCount)
            for (v, p) in ball.positions.enumerated() { result[source[v]] = (p - center) / radius }
            return result
        }
        for brush in [SculptBrush.draw, .clay, .crease, .smooth, .pinch, .grab, .elastic, .snakeHook, .twist, .flatten] {
            let reference = try worked(1, .zero, brush)
            let moved = reference.filter { abs(length($0) - 1) > 1e-3 }.count
            if ![.smooth, .pinch, .flatten, .twist].contains(brush) { XCTAssertGreaterThan(moved, 50, "\(brush)") }
            // Away from the origin a coordinate is rounded to what a Float holds there: about a ten-thousandth of
            // the small ball's radius half a meter out, and three hundredths of a meter on the far one.
            for (radius, center, slack) in [(Float(0.0005), V3.zero, Float(2e-4)), (0.0005, V3(0.25, -0.5, 0.125), 1.5e-3),
                                            (5000, V3(400_000, -300_000, 250_000), 2e-3)] {
                let other = try worked(radius, center, brush)
                var worst: Float = 0
                for (p, q) in zip(reference, other) { worst = max(worst, length(p - q)) }
                XCTAssertLessThan(worst, slack, "\(brush) at radius \(radius)")
            }
        }
    }

    func testStrokesThatMissOrHoldStillChangeNothing() throws {
        let ball = try Sculpt(SculptFixtures.ball(16))
        var copy = ball
        // No samples, a stroke out in the air, and a brush pressed with no strength.
        for samples in [[], [BrushSample(V3(5, 5, 5), normal: up), BrushSample(V3(6, 5, 5), normal: up)]] {
            for brush in SculptBrush.allCases {
                let change = try copy.apply(stroke(brush, samples))
                XCTAssertTrue(change.update.isEmpty, "\(brush)")
            }
        }
        for brush in SculptBrush.allCases where brush != .group {
            let change = try copy.apply(stroke(brush, SculptFixtures.arc(V3(0, 1, 0), V3(1, 0, 0), from: 0, to: 0.3), strength: 0))
            XCTAssertTrue(change.update.isEmpty, "\(brush)")
        }
        XCTAssertEqual(copy, ball)
        // One sample is one dab: it works, and twice gives the same bytes.
        var a = ball, b = ball
        try a.apply(stroke(.draw, [BrushSample(V3(0, 1, 0), normal: up)]))
        try b.apply(stroke(.draw, [BrushSample(V3(0, 1, 0), normal: up)]))
        XCTAssertEqual(a, b)
        XCTAssertGreaterThan(a.position(vertex(ball, near: V3(0, 1, 0))).y, 1.02)
        // A grab that does not travel leaves the surface alone.
        var still = ball
        let change = try still.apply(stroke(.grab, [BrushSample(V3(0, 1, 0), normal: up), BrushSample(V3(0, 1, 0), normal: up)]))
        XCTAssertTrue(change.update.isEmpty)
        // Settings out of range are named, and nothing changes.
        for (message, edit) in [("depth must be", { (s: inout SculptStroke) in s.depth = 3 }), ("pinch must be", { $0.pinch = -1 }),
                                ("volume must be", { $0.volume = 2 }), ("turn must be", { $0.turn = 10 }),
                                ("autosmooth must be", { $0.autosmooth = 1.5 }), ("group must be", { $0.group = -2 })] {
            XCTAssertThrowsError(try still.apply(stroke(.draw, [BrushSample(V3(0, 1, 0), normal: up)], edit))) {
                XCTAssertTrue("\($0)".contains(message), "\($0)")
            }
        }
        XCTAssertEqual(still, ball)
    }
}
