import XCTest
@testable import Meridian

/// A triangle mesh leaves a contact on an edge or a corner to the face that
/// owns it, and owns only edges bent more than a few degrees. At a gentle
/// ridge or a peak every face around passed the contact on, and a ball
/// there fell into the ground. With `claimed` a contact that nothing
/// around it rises above is kept.
final class UnclaimedContactTests: XCTestCase {
    /// The land of the landscape scene alone, and the scene it came from.
    static func land(without: Set<PhysicsChange> = []) throws -> (game: Game, scene: Game, surface: TriangleMesh) {
        let (scene, _) = try PhysicsBenchmark.landscape.build()
        let game = Game(seed: 7, terrain: false)
        game.register(mesh: try XCTUnwrap(scene.mesh("land")), as: "land")
        try game.upsert(try XCTUnwrap(scene.entities["land"]))
        game.physicsWorld.changes = PhysicsChanges(without: without)
        game.step()
        let surface = try XCTUnwrap(game.physicsWorld.bodies.compactMap(\.mesh).first)
        return (game, scene, surface)
    }

    /// How far `p` lies above the land, negative below it.
    static func height(of p: D3, over surface: TriangleMesh) -> Double {
        var best = Double.infinity, sign = 1.0
        surface.tree.overlapping(p - D3(repeating: 1.5), p + D3(repeating: 1.5)) { t in
            let (a, b, c) = surface.triangle(t)
            let q = closest(p, a, b, c), d = (p - q).norm
            if d < best { (best, sign) = (d, ((p - q) * surface.normals[t]).sum() >= -1e-12 ? 1 : -1) }
        }
        return best * sign
    }

    /// The point of triangle abc nearest p.
    static func closest(_ p: D3, _ a: D3, _ b: D3, _ c: D3) -> D3 {
        let ab = b - a, ac = c - a, ap = p - a
        let d1 = (ab * ap).sum(), d2 = (ac * ap).sum()
        if d1 <= 0 && d2 <= 0 { return a }
        let bp = p - b, d3 = (ab * bp).sum(), d4 = (ac * bp).sum()
        if d3 >= 0 && d4 <= d3 { return b }
        let vc = d1 * d4 - d3 * d2
        if vc <= 0 && d1 >= 0 && d3 <= 0 { return a + ab * (d1 / (d1 - d3)) }
        let cp = p - c, d5 = (ab * cp).sum(), d6 = (ac * cp).sum()
        if d6 >= 0 && d5 <= d6 { return c }
        let vb = d5 * d2 - d1 * d6
        if vb <= 0 && d2 >= 0 && d6 <= 0 { return a + ac * (d2 / (d2 - d6)) }
        let va = d3 * d6 - d5 * d4
        if va <= 0 && d4 - d3 >= 0 && d5 - d6 >= 0 { return b + (c - b) * ((d4 - d3) / ((d4 - d3) + (d5 - d6))) }
        let den = 1 / (va + vb + vc)
        return a + ab * (vb * den) + ac * (vc * den)
    }

    /// Ball b079 of the landscape, set alone on the land where it fell
    /// through: on an edge between two faces two degrees apart, next to a
    /// corner whose faces all pass the contact on. It must touch the land
    /// every tick and never sink a centimetre into it. Without `claimed` it
    /// drops through with no contact at all.
    func testTheBallThatFellThroughTheLandscapeStaysOnIt() throws {
        for left in [Set<PhysicsChange>(), [.claimed]] {
            let (game, scene, surface) = try Self.land(without: left)
            var ball = try XCTUnwrap(scene.entities["b079"])
            XCTAssertEqual(ball.body?.shape, .sphere)
            ball.position = D3(4.0998, 0.6, -4.1084)
            ball.velocity = .zero
            try game.upsert(ball)
            let radius = Double(ball.scale.x) / 2
            var deepest = 0.0, bare = 0
            for _ in 0..<20 {
                game.step()
                let p = try XCTUnwrap(game.entities["b079"]).position
                deepest = max(deepest, radius - Self.height(of: p, over: surface))
                if game.contacts.isEmpty { bare += 1 }
            }
            if left.isEmpty {
                XCTAssertLessThan(deepest, 0.01)
                XCTAssertEqual(bare, 0)
            } else {
                XCTAssertGreaterThan(deepest, 0.05)
                XCTAssertGreaterThan(bare, 0)
            }
        }
    }

    /// Balls let go just above every corner and the middle of every edge of
    /// the land over two metres around that spot: none may sink a
    /// centimetre into it. Without `claimed` some do, by more than five.
    func testBallsDroppedOnEveryCornerAndEdgeOfTheLandStayOnIt() throws {
        let (_, scene, surface) = try Self.land()
        let centre = D3(4.1, 0, -4.1), half = 1.0
        func near(_ p: D3) -> Bool { abs(p.x - centre.x) <= half && abs(p.z - centre.z) <= half }
        var targets = surface.vertices.filter(near)
        for t in 0..<surface.count {
            let (a, b, c) = surface.triangle(t)
            for (u, w) in [(a, b), (b, c), (c, a)] where u.x < w.x || (u.x == w.x && u.z < w.z) {
                let middle = (u + w) * 0.5
                if near(middle) { targets.append(middle) }
            }
        }
        XCTAssertGreaterThan(targets.count, 60)
        let mesh = try XCTUnwrap(scene.mesh("land")), land = try XCTUnwrap(scene.entities["land"])
        for left in [Set<PhysicsChange>(), [.claimed]] {
            var sunk = [Double]()
            for size in [0.6, 0.2] {
                for target in targets {
                    let game = Game(seed: 7, terrain: false)
                    game.register(mesh: mesh, as: "land")
                    try game.upsert(land)
                    game.physicsWorld.changes = PhysicsChanges(without: left)
                    let ball = Entity(id: "ball", mesh: "sphere", position: target + D3(0, size / 2 + 0.01, 0),
                                      scale: V3(repeating: Float(size)),
                                      body: Body(mass: Float(400 * size * size * size), restitution: 0.1, shape: .sphere))
                    try game.upsert(ball)
                    var deepest = 0.0
                    for _ in 0..<30 {
                        game.step()
                        let p = try XCTUnwrap(game.entities["ball"]).position
                        deepest = max(deepest, size / 2 - Self.height(of: p, over: surface))
                    }
                    sunk.append(deepest)
                }
            }
            if left.isEmpty {
                XCTAssertEqual(sunk.filter { $0 > 0.01 }.count, 0, "worst \(sunk.max() ?? 0)")
            } else {
                XCTAssertGreaterThan(sunk.filter { $0 > 0.05 }.count, 0)
            }
        }
    }
}
