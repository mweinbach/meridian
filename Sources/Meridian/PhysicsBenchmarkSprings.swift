import Foundation

/// The benchmark scene for bodies that a spring pushes at what they touch:
/// thin plates, blades and slabs held against thin walls, posts and floors
/// by springs from soft to far stiffer than a substep resolves, and two
/// chains of sprung links swung onto rails. Built from integers alone, like
/// the others, and replaying to the last bit.
extension PhysicsBenchmark {
    /// How far a blade of `sprung` turns before it meets its post, in radians.
    public static let sprungAngle = 1.4

    /// The springs of `sprung`: four by frequency with a fifth of critical
    /// damping, and four in newtons a metre, or newton-metres a radian,
    /// with no damping at all.
    static func sprungSpring(_ n: Int, target: Double) -> Joint.Spring {
        n % 8 < 4 ? Joint.Spring(target: target, frequency: [5, 30, 200, 1e4][n % 4], dampingRatio: 0.2)
            : Joint.Spring(target: target, stiffness: [1e3, 1e6, 1e10, 1e15][n % 4], damping: 0)
    }

    /// Thirty-six bodies. Eight plates a centimetre thick on slides, each
    /// pulled at a two-centimetre wall a metre off by a spring that wants it
    /// a metre beyond. Eight two-metre blades a centimetre thick on hinges
    /// whose springs want them past a two-centimetre post, and four more
    /// fixed to a hub that the spring turns. Four slabs a centimetre thick
    /// pulled down onto a two-centimetre floor by a distance spring anchored
    /// under it. Two chains of four thin links, sprung straight and swung
    /// onto a rail. A body that is stopped where it touches lies there and
    /// the scene sleeps; one that is not goes through, or shakes for ever.
    func buildSprung(_ game: Game) throws {
        let angle = Self.sprungAngle
        for n in 0..<8 {
            let at = D3(Double(n) * 6, 1, 0)
            try game.upsert(Entity(id: "plate\(n)", position: at, scale: V3(0.01, 1, 1),
                                   body: Body(mass: 2, restitution: 0, friction: 0.3)))
            var slide = try game.joint(.slider, a: "plate\(n)", anchor: at, axis: D3(1, 0, 0))
            slide.linear[0].spring = Self.sprungSpring(n, target: 2)
            try game.setBodyJoint(slide, named: "plate\(n).slide")
            try game.upsert(Entity(id: "plate\(n).wall", position: at + D3(1, 0, 0), scale: V3(0.02, 3, 3), solid: true))
        }
        for n in 0..<12 {
            let welded = n >= 8, name = (welded ? "hub" : "blade") + "\(n % 8)"
            let centre = D3(Double(n % 8) * 6, welded ? 1.2 : 1, welded ? 16 : 8)
            try game.upsert(Entity(id: name, position: centre, scale: V3(2, 0.2, 0.01),
                                   body: Body(mass: 2, restitution: 0, friction: 0.3)))
            var sprung = name
            if welded {
                sprung = name + ".arm"
                try game.upsert(Entity(id: sprung, position: centre - D3(0, 0.2, 0), scale: V3(repeating: 0.2),
                                       body: Body(mass: 1, restitution: 0, friction: 0.3)))
                try game.setBodyJoint(try game.joint(.fixed, a: name, b: sprung, anchor: centre - D3(0, 0.1, 0)),
                                      named: name + ".weld")
            }
            var hinge = try game.joint(.hinge, a: sprung, anchor: D3(centre.x, 1, centre.z), axis: D3(0, 1, 0))
            // The welded four take a stiffness of each kind: 30 Hz, 10 kHz, 10⁶ and 10¹⁵ N·m a radian.
            hinge.angular[0].spring = Self.sprungSpring(welded ? [1, 3, 5, 7][n % 4] : n, target: angle + 1.2)
            try game.setBodyJoint(hinge, named: name + ".hinge")
            try game.upsert(Entity(id: name + ".post", position: centre + D3(0.9 * cos(angle), 0, -0.9 * sin(angle)),
                                   scale: V3(0.02, 1, 0.02), solid: true))
        }
        for n in 0..<4 {
            let at = D3(Double(n) * 6, 1, 24)
            try game.upsert(Entity(id: "slab\(n)", position: at, scale: V3(1, 0.01, 1),
                                   body: Body(mass: 2, restitution: 0, friction: 0.3)))
            try game.setJoint(DistanceJoint(a: "slab\(n)", anchorB: at - D3(0, 2, 0), length: 0.001, mode: .spring,
                                            frequency: [5, 20, 40, 60][n], dampingRatio: 0.2), named: "slab\(n).tether")
            try game.upsert(Entity(id: "slab\(n).floor", position: at - D3(0, 1, 0), scale: V3(4, 0.02, 4), solid: true))
        }
        for n in 0..<2 {
            let origin = D3(Double(n) * 12, 1, 34)
            for k in 0..<4 {
                let name = "chain\(n).link\(k)"
                try game.upsert(Entity(id: name, position: origin + D3(0.25 + 0.5 * Double(k), 0, 0), scale: V3(0.5, 0.2, 0.02),
                                       body: Body(mass: 0.5, restitution: 0, friction: 0.3)))
                var hinge = try game.joint(.hinge, a: name, b: k == 0 ? nil : "chain\(n).link\(k - 1)",
                                           anchor: origin + D3(0.5 * Double(k), 0, 0), axis: D3(0, 1, 0))
                hinge.angular[0].spring = Joint.Spring(target: k == 0 ? angle + 1.2 : 0, frequency: n == 0 ? 200 : 1e4,
                                                       dampingRatio: 0.2)
                try game.setBodyJoint(hinge, named: name + ".hinge")
            }
            // The rail lies along the radius, so that no link can slip round its end.
            try game.upsert(Entity(id: "chain\(n).rail", position: origin + D3(0, 0, -1.5), scale: V3(0.02, 0.02, 2.4),
                                   solid: true))
        }
    }

    /// How many of the plates, blades, hubs, slabs and chains of `sprung` that a wall, a post, a
    /// floor or a rail stands in the way of are now beyond it, of twenty-six.
    public static func sprungThrough(_ game: Game) -> Int {
        var through = 0
        func heading(_ id: String, about centre: D3? = nil) -> Double {
            guard let e = game.entities[id] else { return 0 }
            let tip = centre.map { e.position - $0 } ?? e.rotation.rotate(D3(1, 0, 0))
            return atan2(-tip.z, tip.x)
        }
        for n in 0..<8 {
            if let plate = game.entities["plate\(n)"], plate.position.x - Double(n) * 6 > 1 { through += 1 }
            if heading("blade\(n)") > sprungAngle + 0.1 || heading("blade\(n)") < -0.5 { through += 1 }
        }
        for n in 0..<4 {
            if heading("hub\(n)") > sprungAngle + 0.1 || heading("hub\(n)") < -0.5 { through += 1 }
            if let slab = game.entities["slab\(n)"], slab.position.y < 0 { through += 1 }
        }
        for n in 0..<2 {
            let turned = heading("chain\(n).link3", about: D3(Double(n) * 12, 1, 34))
            if turned > 0.5 * .pi + 0.1 || turned < -0.5 { through += 1 }
        }
        return through
    }
}
