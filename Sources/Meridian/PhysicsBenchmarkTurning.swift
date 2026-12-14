import Foundation

/// The benchmark scenes for bodies that a motor turns and bodies that roll
/// and spin: what a driven blade does when it meets something thin, and how
/// far a ball, a capsule or a cylinder goes before it lies still. Like the
/// others they are built from integers alone and replay to the last bit.
extension PhysicsBenchmark {
    /// How far a blade of `mill` turns before it meets its post, in radians.
    public static let millAngle = 2.3

    func buildTurning(_ game: Game) throws {
        switch self {
        case .mill: try Self.mill(game)
        default: try Self.rollers(game)
        }
    }

    /// Fourteen two-metre blades a centimetre thick, each on a 400 N·m motor
    /// asking for 60 rad/s, and a two-centimetre fixed post in the path of
    /// each. Seven blades hang on the motor's own hinge; seven are fixed to
    /// a hub that the motor turns. Every post stands at the same angle, so
    /// the blades arrive together and none is helped by the slice another's
    /// impact cuts. A blade that is swept stops at its post and the scene
    /// sleeps; one that is not goes on turning. Hardest at one substep.
    private static func mill(_ game: Game) throws {
        for n in 0..<14 {
            let welded = n >= 7, name = (welded ? "hub" : "blade") + "\(n % 7)", angle = millAngle
            let centre = D3(Double(n % 7 - 3) * 5, welded ? 1.2 : 1, welded ? 6 : 0)
            try game.upsert(Entity(id: name, position: centre, scale: V3(2, 0.2, 0.01),
                                   body: Body(mass: 2, restitution: 0, friction: 0.3)))
            var driven = name
            if welded {
                driven = name + ".arm"
                try game.upsert(Entity(id: driven, position: centre - D3(0, 0.2, 0), scale: V3(repeating: 0.2),
                                       body: Body(mass: 1, restitution: 0, friction: 0.3)))
                try game.setBodyJoint(try game.joint(.fixed, a: name, b: driven, anchor: centre - D3(0, 0.1, 0)),
                                      named: name + ".weld")
            }
            let axle = D3(centre.x, 1, centre.z)
            var motor = try game.joint(.hinge, a: driven, anchor: axle, axis: D3(0, 1, 0))
            motor.angular[0].motor = Joint.Motor(velocity: 60, maxForce: 400)
            try game.setBodyJoint(motor, named: name + ".motor")
            try game.upsert(Entity(id: name + ".post", position: centre + D3(0.9 * cos(angle), 0, -0.9 * sin(angle)),
                                   scale: V3(0.02, 1, 0.02), solid: true))
        }
    }

    /// Forty bodies on two cloths that resist rolling and spinning: balls,
    /// capsules and cylinders sent rolling at one to three metres a second,
    /// balls spun in place, and balls on two ramps, one shallower than the
    /// rolling angle and one steeper, whose balls roll off onto an apron.
    /// Every one of them should lie still in the end, each as far along as
    /// its coefficient gives.
    private static func rollers(_ game: Game) throws {
        var felt = PhysicalMaterial.preset(.stone), baize = felt
        (felt.rolling, felt.spin) = (0.05, 0.03)
        (baize.rolling, baize.spin) = (0.02, 0.01)
        try game.setPhysicalMaterial(felt, named: "felt")
        try game.setPhysicalMaterial(baize, named: "baize")
        // Two cloths side by side, and a third below the foot of the ramps.
        for (name, centre, size) in [("felt", D3(-30, -0.5, 0), V3(60, 1, 160)), ("baize", D3(30, -0.5, 0), V3(60, 1, 160)),
                                     ("apron", D3(0, -1.5, 125), V3(30, 1, 90))] {
            var cloth = Entity(id: name, position: centre, scale: size, solid: true)
            cloth.physicalMaterial = name == "baize" ? "baize" : "felt"
            try game.upsert(cloth)
        }
        for n in 0..<32 {
            // Lanes three metres apart, sixteen on each cloth.
            let lane = D3((Double(n % 16) + 0.5) * 3 * (n < 16 ? -1 : 1), 0, -40)
            let kind = n % 16 < 6 ? 0 : n % 16 < 9 ? 1 : n % 16 < 12 ? 2 : 3
            let radius = 0.2 + 0.1 * unit(n, 11), speed = 1 + 2 * unit(n, 12)
            var scale = V3(repeating: Float(2 * radius))
            var body = Body(mass: 0, restitution: 0, shape: kind == 1 ? .capsule : kind == 2 ? .cylinder : .sphere)
            if kind == 1 || kind == 2 {
                // Lying across its lane, twice as long as it is wide.
                scale.x *= 2
                body.collider = ColliderSettings(axis: .x)
            }
            body.mass = Float(400 * body.volume(scale: scale))
            // Rolling without slipping along its lane, or spinning where it stands.
            body.angularVelocity = kind == 3 ? V3(0, Float(5 + 15 * unit(n, 13)), 0) : V3(Float(speed / radius), 0, 0)
            try game.upsert(Entity(id: "r" + String(100 + n).dropFirst(), mesh: kind == 0 || kind == 3 ? "sphere" : "cube",
                                   position: lane + D3(0, radius, 0), scale: scale,
                                   velocity: kind == 3 ? .zero : D3(0, 0, speed), body: body))
        }
        for (n, tangent) in [0.03, 0.08].enumerated() {
            let tilt = atan(tangent), up = D3(0, cos(tilt), sin(tilt)), origin = D3(0, 0, 100 + 30 * Double(n))
            var ramp = Entity(id: "ramp\(n)", position: origin - up * 0.5, scale: V3(12, 1, 24), solid: true)
            ramp.rotation = Quaternion(axis: D3(1, 0, 0), angle: tilt)
            ramp.physicalMaterial = "felt"
            try game.upsert(ramp)
            for k in 0..<4 {
                let radius = 0.2 + 0.03 * Double(k)
                try game.upsert(Entity(id: "s\(n)\(k)", mesh: "sphere", position: origin + D3(Double(k) * 2 - 3, 0, 0) + up * radius,
                                       scale: V3(repeating: Float(2 * radius)),
                                       body: Body(mass: Float(400 * 4.19 * radius * radius * radius), restitution: 0, shape: .sphere)))
            }
        }
    }
}
