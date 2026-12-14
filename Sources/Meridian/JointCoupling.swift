import Foundation

/// Ties one axis of a joint to one axis of another.
///
/// A gear holds `rateA + ratio · rateB = 0`. Two meshing wheels of NA and NB
/// teeth turn in opposite senses, so their ratio is NB / NA; a belt, which
/// turns them the same way, has a negative ratio. Pairing a linear axis with
/// an angular one makes a rack and pinion, with the pinion radius as ratio.
///
/// A pulley is a cord over the two axes: `qA + ratio · qB ≤ length`. It only
/// pulls, and goes slack when the sum is shorter.
public struct JointCoupling: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case gear, pulley }
    public var kind: Kind
    /// Names of the two joints.
    public var a, b: String
    /// x, y, z, twist, swingY or swingZ on each.
    public var axisA, axisB: String
    public var ratio: Double
    /// Pulley only: the cord length in the units of A's axis.
    public var length: Double?

    public init(_ kind: Kind = .gear, a: String, axisA: String = "twist", b: String, axisB: String = "twist",
                ratio: Double = 1, length: Double? = nil) {
        self.kind = kind
        self.a = a
        self.b = b
        self.axisA = axisA
        self.axisB = axisB
        self.ratio = ratio
        self.length = length
    }

    private enum CodingKeys: String, CodingKey { case kind, a, b, axisA, axisB, ratio, length }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(c.decodeIfPresent(Kind.self, forKey: .kind) ?? .gear, a: c.decode(String.self, forKey: .a),
                      axisA: c.decodeIfPresent(String.self, forKey: .axisA) ?? "twist", b: c.decode(String.self, forKey: .b),
                      axisB: c.decodeIfPresent(String.self, forKey: .axisB) ?? "twist",
                      ratio: c.decodeIfPresent(Double.self, forKey: .ratio) ?? 1,
                      length: c.decodeIfPresent(Double.self, forKey: .length))
    }

    func validate(_ name: String, joints: [String: Joint]) throws {
        func fail(_ reason: String) -> JointError { JointError("Coupling \(name): \(reason)") }
        guard !name.isEmpty, name.count <= 160 else { throw JointError("A coupling name has 1 to 160 characters") }
        guard a != b else { throw fail("needs two different joints") }
        for (joint, axis) in [(a, axisA), (b, axisB)] {
            guard let definition = joints[joint] else { throw fail("no joint named \(joint)") }
            guard let entry = definition[axis: axis]
            else { throw fail("\(axis) is not an axis; use " + Joint.axisNames.joined(separator: ", ")) }
            guard entry.motion != .locked else { throw fail("\(axis) of \(joint) is locked and cannot turn or slide") }
        }
        guard ratio.isFinite, (1e-6...1e6).contains(abs(ratio)) else { throw fail("ratio is 1e-6...1e6 in size, either sign") }
        switch kind {
        case .gear: guard length == nil else { throw fail("only a pulley has a length") }
        case .pulley:
            guard let length, abs(length) <= 1e9 else { throw fail("a pulley needs a length within ±1e9") }
        }
    }
}

/// A coupling bound to its two joints for one tick.
struct CouplingLink {
    let name: String
    let coupling: JointCoupling
    /// Positions of the two joints among the tick's links, and the axes.
    let a, b, axisA, axisB: Int
}

/// One row over as many as four bodies: the two axis rows it ties.
struct CouplingRow {
    let link: Int
    let a, b: JointRow
    let ratio, k: Double
    var bias = 0.0, lower = -Double.infinity, upper = Double.infinity
    var impulse = 0.0, resumed = 0.0
    var correction = 0.0, displacement = 0.0
    var projects = false

    init?(link: Int, _ a: JointRow, _ b: JointRow, ratio: Double) {
        self.link = link
        self.a = a
        self.b = b
        self.ratio = ratio
        // The two joints usually share a housing. When it can move, each
        // row's impulse also turns the other's.
        k = a.free + ratio * ratio * b.free + 2 * ratio * a.coupling(b)
        guard k > 1e-30 else { return nil }
    }

    func speed(_ bodies: [RigidBody]) -> Double {
        a.speed(bodies[a.i].motion, bodies[a.j].motion) + ratio * b.speed(bodies[b.i].motion, bodies[b.j].motion)
    }

    private static func push(_ row: JointRow, _ delta: Double, _ bodies: inout [RigidBody]) {
        var motion = bodies[row.i].motion
        row.push(delta, &motion, &bodies[row.j].motion)
        bodies[row.i].motion = motion
    }

    func apply(_ delta: Double, _ bodies: inout [RigidBody]) {
        Self.push(a, delta, &bodies)
        Self.push(b, ratio * delta, &bodies)
    }

    mutating func solve(_ bodies: inout [RigidBody]) -> Double {
        let next = min(upper, max(lower, impulse - (speed(bodies) + bias) / k))
        let delta = next - impulse
        impulse = next
        apply(delta, &bodies)
        return abs(delta) * k
    }

    func shift(_ delta: Double, _ shifts: inout [RigidMotion]) {
        for (row, amount) in [(a, delta), (b, ratio * delta)] {
            var shift = shifts[row.i]
            row.push(amount, &shift, &shifts[row.j])
            shifts[row.i] = shift
        }
    }

    mutating func project(_ shifts: inout [RigidMotion]) -> Double {
        guard projects else { return 0 }
        let moved = a.speed(shifts[a.i], shifts[a.j]) + ratio * b.speed(shifts[b.i], shifts[b.j])
        let next = min(0, displacement + (correction - moved) / k)
        let delta = next - displacement
        displacement = next
        shift(delta, &shifts)
        return abs(delta) * k
    }
}
