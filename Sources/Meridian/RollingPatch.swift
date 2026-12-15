import Foundation

/// How a collider's surface is curved where a contact meets it.
struct RollingCurve {
    /// Metres. Zero where the surface is flat.
    var radius = 0.0
    /// The one direction in the contact plane the body rolls along, when it
    /// lies on a line: a capsule or a cylinder on its side. A ball has none
    /// and rolls any way.
    var track: D3?
    /// Metres of that line.
    var length = 0.0
}

extension RigidBody {
    /// The curve a contact with this normal meets. A ball is round all
    /// over. A capsule lying on its side, and a cylinder on its, touch
    /// along a line and roll about their own axis alone; on a cap a capsule
    /// is a ball, on its rim a cylinder rolls as a tilted coin does, and on
    /// a flat end it does not roll at all. Everything else has flat sides.
    func curve(across normal: D3) -> RollingCurve {
        switch shape?.form {
        case nil: return RollingCurve(radius: radius)
        case .capsule(let axis, let half, let radius):
            let along = basis[axis]
            guard half > 0, abs(normal.projected(on: along)) < RollingCurve.level else { return RollingCurve(radius: radius) }
            return RollingCurve(radius: radius, track: RollingCurve.track(normal, along), length: 2 * half)
        case .cylinder(let axis, let half, let radius):
            let along = basis[axis], lean = abs(normal.projected(on: along))
            if lean > RollingCurve.flat { return RollingCurve() }
            guard lean < RollingCurve.level else { return RollingCurve(radius: radius) }
            return RollingCurve(radius: radius, track: RollingCurve.track(normal, along), length: 2 * half)
        default: return RollingCurve()
        }
    }
}

extension RollingCurve {
    /// The sine of the angle within which a body lies on its side, a little
    /// over a degree, and the cosine within which it stands on a flat end.
    static let level = 0.02, flat = 0.999

    static func track(_ normal: D3, _ along: D3) -> D3 {
        let across = normal.crossed(with: along)
        return across / across.norm
    }

    /// The cube root of a positive number by Newton's method from a power
    /// of two, so that it is the same arithmetic on every platform.
    static func cubeRoot(_ value: Double) -> Double {
        guard value > 0, value.isFinite else { return 0 }
        var x = Double(sign: .plus, exponent: Int(value.exponent) / 3, significand: 1)
        for _ in 0..<8 { x = (2 * x + value / (x * x)) / 3 }
        return x
    }
}

/// The patch two colliders meet over, which is what resists one rolling
/// and spinning on the other.
///
/// What rolls. With `n` the contact normal from b to a, `s` the speed at
/// which a's surface slides over b's where they touch, and `ω` the spin of
/// a relative to b, the point of contact travels over the two surfaces at
/// a mean speed of
///
///     u = lean · s + R · ω × n,    lean = ½ (1/Ra − 1/Rb) / (1/Ra + 1/Rb)
///
/// where Ra and Rb are the radii of the two surfaces there, a flat one
/// counting as no curvature, and R the one radius the pair rolls on,
/// Ra·Rb / (Ra + Rb). This is the rolling velocity of contact mechanics:
/// the speed of the material of each body through the patch, averaged over
/// the two. For a ball on a floor it is the speed of the ball's centre
/// when nothing slips. Rolling resistance is a moment about `n × u`, the
/// axis a turn about which makes that travel, and it grows with the share
/// of the travel that is rolling and not sliding: 1 − |s| / (2 |u|), which
/// is one for rolling without slip and nothing for a body that slides
/// without turning or turns without travelling. The part of `ω` along `n`
/// makes no travel at all, since `n × n` is nothing: a body pivoting on the
/// spot is resisted by spin friction about `n` and by nothing else. A body
/// on a line rolls only across the line, so `u` and `s` are taken along
/// the line's `track`.
///
/// How large. The two surfaces touch over a patch of half-width `a`, of
/// which their relief gives `√(R · roughness)` however light the load, and
/// the load adds the Hertz contact of the two materials: for a ball
/// `a = ∛(3 N R / 4 E*)`, for a roller on a line of length L
/// `b = √(4 N R / π L E*)`, with N the load in newtons and E* the pair's
/// effective modulus. The moment arm against rolling is the pair's loss
/// factor times the half-width, and against spinning its friction times
/// it, each part with the factor its pressure gives: the relief as before,
/// 1 and ⅔; the Hertz part 3π/16 for a ball both ways, which is Johnson's
/// figure for elastic hysteresis and the moment of Coulomb friction over a
/// Hertz circle, and ⅔ and 4/3π for a roller.
struct RollingPatch {
    let radius, lean, length: Double
    let track: D3?

    init(_ a: RigidBody, _ b: RigidBody, normal: D3) {
        let one = a.curve(across: normal), two = b.curve(across: normal)
        let ra = one.radius, rb = two.radius
        radius = ra > 0 && rb > 0 ? ra * rb / (ra + rb) : max(ra, rb)
        let ka = ra > 0 ? 1 / ra : 0, kb = rb > 0 ? 1 / rb : 0
        lean = radius > 0 ? 0.5 * (ka - kb) / (ka + kb) : 0
        switch (one.track, two.track) {
        case (let line?, nil) where rb == 0: (track, length) = (line, one.length)
        case (nil, let line?) where ra == 0: (track, length) = (line, two.length)
        case (let line?, let other?) where abs(line.projected(on: other)) > 0.98:
            (track, length) = (line, min(one.length, two.length))
        default: (track, length) = (nil, 0)
        }
    }

    /// The half-width of the patch in metres, and the two moment arms over
    /// the rolling radius before loss and friction: against rolling, to a
    /// quarter at most, and against spinning, to a sixth. `load` is what
    /// the pair bears in newtons, shared among `rows` points of contact.
    func slopes(_ pair: ContactMaterial, load: Double, rows: Int) -> (width: Double, rolling: Double, spin: Double) {
        guard radius > 0 else { return (0, 0, 0) }
        let relief = radius * pair.roughness, share = max(0, load) / Double(max(1, rows))
        var dent = 0.0, roll = 0.0, twist = 0.0
        if share > 0, track != nil, length > 0 {
            dent = 4 * share * radius / (.pi * (length / Double(max(1, rows))) * pair.effectiveModulus)
            roll = dent * 4 / 9
            twist = dent * 16 / (9 * .pi * .pi)
        } else if share > 0 {
            let half = RollingCurve.cubeRoot(3 * share * radius / (4 * pair.effectiveModulus))
            dent = half * half
            roll = dent * 9 * .pi * .pi / 256
            twist = roll
        }
        return ((relief + dent).squareRoot(), min(0.25, (relief + roll).squareRoot() / radius),
                min(0.25 * 2 / 3, (relief * 4 / 9 + twist).squareRoot() / radius))
    }
}
