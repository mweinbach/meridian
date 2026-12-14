import Foundation

/// The benchmark scenes made of six-axis joints. Like the others they are
/// built from integers alone and replay to the last bit.
extension PhysicsBenchmark {
    /// Scenes whose drift is the largest error of any six-axis joint.
    public var jointed: Bool { self == .bridge || self == .ragdolls || self == .cart || self == .crowd }

    func buildJoints(_ game: Game, capsules: Bool = false) throws {
        switch self {
        case .bridge: try Self.bridge(game)
        case .ragdolls: try Self.figures(game, capsules: capsules)
        case .cart: try Self.cart(game)
        default: break
        }
    }

    /// Thirty four-kilogram planks hinged end to end between two posts, hung
    /// in a shallow arc, with six forty-kilogram crates dropped along it.
    private static func bridge(_ game: Game) throws {
        let planks = 30, bend = 0.04, radius = 0.25 / sin(bend / 2), top = 6.0
        // Hinge points on an arc that sags below the posts.
        func point(_ i: Int) -> D3 {
            let angle = (Double(i) - Double(planks) / 2) * bend
            return D3(radius * sin(angle), top + radius * (cos(Double(planks) / 2 * bend) - cos(angle)), 0)
        }
        for i in 0..<planks {
            let a = point(i), b = point(i + 1), along = b - a
            let turn = Quaternion(axis: D3(0, 0, 1), angle: atan2(along.y, along.x))
            var plank = Entity(id: "plank\(i)", position: (a + b) / 2, scale: V3(0.46, 0.08, 1.6),
                               body: Body(mass: 4, restitution: 0, friction: 0.8))
            plank.rotation = turn
            try game.upsert(plank)
            try game.setBodyJoint(game.joint(.hinge, a: "plank\(i)", b: i == 0 ? nil : "plank\(i - 1)", anchor: a,
                                             axis: D3(0, 0, 1)), named: "pin\(i)")
        }
        try game.setBodyJoint(game.joint(.hinge, a: "plank\(planks - 1)", anchor: point(planks), axis: D3(0, 0, 1)),
                              named: "pin\(planks)")
        for n in 0..<6 {
            let x = (Double(n) - 2.5) * 1.8
            let deck = top + radius * (cos(Double(planks) / 2 * bend) - (1 - x * x / (2 * radius * radius)))
            try game.upsert(Entity(id: "crate\(n)", position: D3(x, deck + 0.75, 0), scale: V3(repeating: 0.6),
                                   body: Body(mass: 40, restitution: 0, friction: 0.8)))
        }
    }

    /// Eight limp figures of eleven bodies each, joined as the humanoid
    /// ragdoll preset joins a skeleton, dropped in a heap onto a floor.
    /// `apart` lays them out two and a half metres from one another instead.
    /// `capsules` makes the arms and legs capsules inscribed in their boxes,
    /// as the preset now fits them; the boxes are what the checksums were taken with.
    static func figures(_ game: Game, count: Int = 8, apart: Bool = false, capsules: Bool = false) throws {
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(40, 1, 40), solid: true))
        struct Part { let name: String; let centre: D3; let size: V3; let mass: Float; let sphere: Bool; var limb = false }
        struct Link { let child, parent: String; let anchor, axis: D3; let hinge: (Double, Double)?; let twist: Double; let swing: (Double, Double) }
        var parts = [Part(name: "pelvis", centre: D3(0, 1.0, 0), size: V3(0.30, 0.20, 0.20), mass: 10, sphere: false),
                     Part(name: "torso", centre: D3(0, 1.34, 0), size: V3(0.32, 0.45, 0.20), mass: 25, sphere: false),
                     Part(name: "head", centre: D3(0, 1.70, 0), size: V3(repeating: 0.22), mass: 5, sphere: true)]
        var links = [Link(child: "torso", parent: "pelvis", anchor: D3(0, 1.10, 0), axis: D3(0, 1, 0), hinge: nil, twist: 0.3, swing: (0.4, 0.4)),
                     Link(child: "head", parent: "torso", anchor: D3(0, 1.58, 0), axis: D3(0, 1, 0), hinge: nil, twist: 0.5, swing: (0.5, 0.5))]
        for (side, x) in [("L", 0.215), ("R", -0.215)] {
            let leg = x < 0 ? -0.09 : 0.09, down = D3(0, -1, 0), across = D3(1, 0, 0)
            parts += [Part(name: "arm" + side, centre: D3(x, 1.38, 0), size: V3(0.09, 0.30, 0.09), mass: 2, sphere: false, limb: true),
                      Part(name: "forearm" + side, centre: D3(x, 1.08, 0), size: V3(0.08, 0.30, 0.08), mass: 1.5, sphere: false, limb: true),
                      Part(name: "thigh" + side, centre: D3(leg, 0.69, 0), size: V3(0.13, 0.42, 0.13), mass: 8, sphere: false, limb: true),
                      Part(name: "shin" + side, centre: D3(leg, 0.27, 0), size: V3(0.10, 0.42, 0.10), mass: 4, sphere: false, limb: true)]
            links += [Link(child: "arm" + side, parent: "torso", anchor: D3(x, 1.53, 0), axis: down, hinge: nil, twist: 0.8, swing: (1.3, 1.3)),
                      Link(child: "forearm" + side, parent: "arm" + side, anchor: D3(x, 1.23, 0), axis: across, hinge: (-2.4, 0.05), twist: 0, swing: (0, 0)),
                      Link(child: "thigh" + side, parent: "pelvis", anchor: D3(leg, 0.90, 0), axis: down, hinge: nil, twist: 0.5, swing: (0.7, 1.2)),
                      Link(child: "shin" + side, parent: "thigh" + side, anchor: D3(leg, 0.48, 0), axis: across, hinge: (-0.05, 2.4), twist: 0, swing: (0, 0))]
        }
        for n in 0..<count {
            let turn = Quaternion(axis: D3(0, 1, 0), angle: Double(n) * 0.785) * Quaternion(axis: D3(1, 0, 0), angle: 0.35 + 0.1 * Double(n % 3))
            let origin = apart ? D3((Double(n % 8) - 3.5) * 2.5, 0.4, (Double(n / 8) - 1.5) * 2.5)
                               : D3((Double(n % 2) - 0.5) * 0.7, 0.4 + Double(n / 4) * 2.3, (Double(n / 2 % 2) - 0.5) * 0.7)
            func world(_ p: D3) -> D3 { origin + turn.rotate(p - D3(0, 1, 0)) + D3(0, 1, 0) }
            let prefix = "doll\(n)."
            for part in parts {
                var body = Entity(id: prefix + part.name, mesh: part.sphere ? "sphere" : "cube", position: world(part.centre),
                                  scale: part.size,
                                  body: Body(mass: part.mass, restitution: 0, friction: 0.8, shape: part.sphere ? .sphere : .box))
                if capsules && part.limb { body.body?.shape = .capsule }
                body.rotation = turn
                try game.upsert(body)
            }
            for link in links {
                var joint = try game.joint(link.hinge == nil ? .coneTwist : .hinge, a: prefix + link.child, b: prefix + link.parent,
                                           anchor: world(link.anchor), axis: turn.rotate(link.axis))
                func limited(_ low: Double, _ high: Double) -> Joint.Axis {
                    Joint.Axis(.limited, limit: Joint.Limit(lower: low, upper: high), friction: 0.7)
                }
                if let range = link.hinge { joint.angular[0] = limited(range.0, range.1) }
                else { joint.angular = [limited(-link.twist, link.twist), limited(-link.swing.0, link.swing.0), limited(-link.swing.1, link.swing.1)] }
                try game.setBodyJoint(joint, named: prefix + link.child)
            }
            // One figure's bodies pass through one another, as a ragdoll's do.
            game.mechanisms.groups["doll\(n)"] = parts.map { prefix + $0.name }
        }
    }

    /// A 300 kg chassis on four sprung wheels, driven by its rear axle across
    /// generated terrain with the front wheels held slightly turned.
    private static func cart(_ game: Game) throws {
        let ground = (game.groundHeight(x: 0, z: 0) ?? 0) + 0.45
        try game.upsert(Entity(id: "chassis", position: D3(0, ground + 0.25, 0), scale: V3(1.4, 0.3, 2.4),
                               body: Body(mass: 300, restitution: 0, friction: 0.6)))
        for (name, x, z) in [("frontL", 1.1, 0.9), ("frontR", -1.1, 0.9), ("rearL", 1.1, -0.9), ("rearR", -1.1, -0.9)] {
            let centre = D3(x, ground, z)
            try game.upsert(Entity(id: name, mesh: "sphere", position: centre, scale: V3(repeating: 0.7),
                                   body: Body(mass: 20, restitution: 0, friction: 1, shape: .sphere)))
            var joint = try game.joint(.wheel, a: name, b: "chassis", anchor: centre, axis: D3(1, 0, 0), up: D3(0, 1, 0))
            joint.linear[1] = Joint.Axis(.limited, limit: Joint.Limit(lower: -0.2, upper: 0.2),
                                         spring: Joint.Spring(stiffness: 30_000, damping: 2_500))
            if z > 0 {
                joint.angular[1] = Joint.Axis(.limited, limit: Joint.Limit(lower: -0.6, upper: 0.6),
                                              spring: Joint.Spring(target: 0.12, stiffness: 4_000, damping: 200))
            } else {
                joint.angular[0].motor = Joint.Motor(velocity: 4 / 0.35, maxForce: 400)
            }
            try game.setBodyJoint(joint, named: name + "Axle")
        }
    }
}
