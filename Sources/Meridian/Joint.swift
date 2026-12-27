import Foundation

public struct JointError: Error, Equatable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// A joint between collider `a` and collider `b`, or the world when `b` is
/// omitted. Each side carries a frame in its own body's axes. The three
/// linear axes are those of B's frame and measure where A's frame origin
/// sits; the three angular axes are twist about the shared X axis and swing
/// about B's Y and Z. Every axis is free, limited or locked, which makes each
/// named kind a preset of the same six-axis joint.
///
/// Units are metres, radians, newtons and newton-metres. Positive motion is
/// A moving along, or turning right-handed about, the axis relative to B.
public struct Joint: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case ball, hinge, slider, fixed, coneTwist, universal, wheel, sixDOF
    }
    public enum Motion: String, Codable, CaseIterable, Sendable { case free, limited, locked }

    public struct Frame: Codable, Equatable, Sendable {
        public var position: D3
        public var rotation: Quaternion
        public static let identity = Frame()

        public init(position: D3 = .zero, rotation: Quaternion = .identity) {
            self.position = position
            self.rotation = rotation
        }

        private enum CodingKeys: String, CodingKey { case position, rotation }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            position = try c.decodeIfPresent(D3.self, forKey: .position) ?? .zero
            rotation = try c.decodeIfPresent(Quaternion.self, forKey: .rotation) ?? .identity
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            if position != .zero { try c.encode(position, forKey: .position) }
            if rotation != .identity { try c.encode(rotation, forKey: .rotation) }
        }
    }

    /// A range for a limited axis. With `stiffness` the stop is a spring
    /// that engages past the range; without it the stop is rigid and
    /// `restitution` sets how much of the arriving speed it returns.
    public struct Limit: Codable, Equatable, Sendable {
        public var lower, upper: Double
        public var restitution: Double?
        public var stiffness, damping: Double?

        public init(lower: Double, upper: Double, restitution: Double? = nil, stiffness: Double? = nil, damping: Double? = nil) {
            self.lower = lower
            self.upper = upper
            self.restitution = restitution
            self.stiffness = stiffness
            self.damping = damping
        }
    }

    /// Drives the axis at a speed with no more than `maxForce`.
    public struct Motor: Codable, Equatable, Sendable {
        public var velocity, maxForce: Double

        public init(velocity: Double, maxForce: Double) {
            self.velocity = velocity
            self.maxForce = maxForce
        }
    }

    /// Pulls the axis towards `target`. Give `stiffness` and `damping` in
    /// physical units, or `frequency` in hertz with a `dampingRatio`, which
    /// scales with the mass the axis moves. Either form is integrated
    /// implicitly and is stable at any stiffness.
    public struct Spring: Codable, Equatable, Sendable {
        public var target: Double
        public var stiffness, damping: Double?
        public var frequency, dampingRatio: Double?
        public var maxForce: Double?

        public init(target: Double = 0, stiffness: Double? = nil, damping: Double? = nil, frequency: Double? = nil,
                    dampingRatio: Double? = nil, maxForce: Double? = nil) {
            self.target = target
            self.stiffness = stiffness
            self.damping = damping
            self.frequency = frequency
            self.dampingRatio = dampingRatio
            self.maxForce = maxForce
        }

        private enum CodingKeys: String, CodingKey { case target, stiffness, damping, frequency, dampingRatio, maxForce }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(target: c.decodeIfPresent(Double.self, forKey: .target) ?? 0,
                          stiffness: c.decodeIfPresent(Double.self, forKey: .stiffness),
                          damping: c.decodeIfPresent(Double.self, forKey: .damping),
                          frequency: c.decodeIfPresent(Double.self, forKey: .frequency),
                          dampingRatio: c.decodeIfPresent(Double.self, forKey: .dampingRatio),
                          maxForce: c.decodeIfPresent(Double.self, forKey: .maxForce))
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            if target != 0 { try c.encode(target, forKey: .target) }
            try c.encodeIfPresent(stiffness, forKey: .stiffness)
            try c.encodeIfPresent(damping, forKey: .damping)
            try c.encodeIfPresent(frequency, forKey: .frequency)
            try c.encodeIfPresent(dampingRatio, forKey: .dampingRatio)
            try c.encodeIfPresent(maxForce, forKey: .maxForce)
        }
    }

    public struct Axis: Codable, Equatable, Sendable {
        public var motion: Motion
        public var limit: Limit?
        public var motor: Motor?
        public var spring: Spring?
        /// Dry resistance: the largest force that opposes motion on this axis.
        public var friction: Double?

        public init(_ motion: Motion = .free, limit: Limit? = nil, motor: Motor? = nil, spring: Spring? = nil,
                    friction: Double? = nil) {
            self.motion = motion
            self.limit = limit
            self.motor = motor
            self.spring = spring
            self.friction = friction
        }

        private enum CodingKeys: String, CodingKey { case motion, limit, motor, spring, friction }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let limit = try c.decodeIfPresent(Limit.self, forKey: .limit)
            try self.init(c.decodeIfPresent(Motion.self, forKey: .motion) ?? (limit == nil ? .free : .limited), limit: limit,
                          motor: c.decodeIfPresent(Motor.self, forKey: .motor),
                          spring: c.decodeIfPresent(Spring.self, forKey: .spring),
                          friction: c.decodeIfPresent(Double.self, forKey: .friction))
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(motion, forKey: .motion)
            try c.encodeIfPresent(limit, forKey: .limit)
            try c.encodeIfPresent(motor, forKey: .motor)
            try c.encodeIfPresent(spring, forKey: .spring)
            try c.encodeIfPresent(friction, forKey: .friction)
        }
    }

    /// Pulls A's frame towards an orientation relative to B's along the
    /// shortest arc, the drive a powered ragdoll uses. `spring.target` is unused.
    public struct OrientationDrive: Codable, Equatable, Sendable {
        public var target: Quaternion
        public var spring: Spring

        public init(target: Quaternion = .identity, spring: Spring) {
            self.target = target
            self.spring = spring
        }
    }

    public var kind: Kind
    public var a: String
    public var b: String?
    public var frameA, frameB: Frame
    /// Exactly three: along B's frame X, Y and Z.
    public var linear: [Axis]
    /// Exactly three: twist about X, then swing about B's Y and Z.
    public var angular: [Axis]
    public var drive: OrientationDrive?
    /// Largest force and torque the joint transmits before it comes apart.
    public var breakForce, breakTorque: Double?
    /// Opt in to progressive failure of a fixed joint. Nil keeps the original instantaneous limits.
    public var bond: BondMaterial? {
        didSet { if bond == nil { bondDamage = nil } }
    }
    public internal(set) var bondDamage: BondDamage?
    public var collideConnected: Bool

    public static let linearNames = ["x", "y", "z"]
    public static let angularNames = ["twist", "swingY", "swingZ"]
    public static let axisNames = linearNames + angularNames

    /// The axes each kind starts from. A wheel is a hinge about X on a slide
    /// along Y; give that slide a spring to make it a suspension.
    public static func defaults(_ kind: Kind) -> (linear: [Axis], angular: [Axis]) {
        let free = Axis(.free), locked = Axis(.locked)
        let cone = Axis(.limited, limit: Limit(lower: -.pi / 4, upper: .pi / 4))
        switch kind {
        case .ball: return ([locked, locked, locked], [free, free, free])
        case .hinge: return ([locked, locked, locked], [free, locked, locked])
        case .slider: return ([free, locked, locked], [locked, locked, locked])
        case .fixed: return ([locked, locked, locked], [locked, locked, locked])
        case .coneTwist: return ([locked, locked, locked], [cone, cone, cone])
        case .universal: return ([locked, locked, locked], [locked, free, free])
        case .wheel:
            return ([locked, Axis(.limited, limit: Limit(lower: -0.1, upper: 0.1)), locked], [free, locked, locked])
        case .sixDOF: return ([free, free, free], [free, free, free])
        }
    }

    public init(_ kind: Kind, a: String, b: String? = nil, frameA: Frame = .identity, frameB: Frame = .identity,
                breakForce: Double? = nil, breakTorque: Double? = nil, collideConnected: Bool = false) {
        self.kind = kind
        self.a = a
        self.b = b
        self.frameA = frameA
        self.frameB = frameB
        (linear, angular) = Self.defaults(kind)
        self.breakForce = breakForce
        self.breakTorque = breakTorque
        self.collideConnected = collideConnected
    }

    /// Axis by name: x, y, z, twist, swingY or swingZ.
    public subscript(axis name: String) -> Axis? {
        get {
            if let i = Self.linearNames.firstIndex(of: name) { return linear[i] }
            return Self.angularNames.firstIndex(of: name).map { angular[$0] }
        }
        set {
            guard let newValue else { return }
            if let i = Self.linearNames.firstIndex(of: name) { linear[i] = newValue }
            else if let i = Self.angularNames.firstIndex(of: name) { angular[i] = newValue }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case kind, a, b, frameA, frameB, linear, angular, drive, breakForce, breakTorque, collideConnected, bond, bondDamage
    }

    private struct AxisKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(c.decode(Kind.self, forKey: .kind), a: c.decode(String.self, forKey: .a),
                      b: c.decodeIfPresent(String.self, forKey: .b),
                      frameA: c.decodeIfPresent(Frame.self, forKey: .frameA) ?? .identity,
                      frameB: c.decodeIfPresent(Frame.self, forKey: .frameB) ?? .identity,
                      breakForce: c.decodeIfPresent(Double.self, forKey: .breakForce),
                      breakTorque: c.decodeIfPresent(Double.self, forKey: .breakTorque),
                      collideConnected: c.decodeIfPresent(Bool.self, forKey: .collideConnected) ?? false)
        drive = try c.decodeIfPresent(OrientationDrive.self, forKey: .drive)
        bond = try c.decodeIfPresent(BondMaterial.self, forKey: .bond)
        bondDamage = try c.decodeIfPresent(BondDamage.self, forKey: .bondDamage)
        func axes(_ key: CodingKeys, _ names: [String], into list: inout [Axis]) throws {
            guard c.contains(key) else { return }
            let nested = try c.nestedContainer(keyedBy: AxisKey.self, forKey: key)
            for key in nested.allKeys {
                guard let i = names.firstIndex(of: key.stringValue) else {
                    throw DecodingError.dataCorruptedError(forKey: key, in: nested,
                        debugDescription: "Unknown axis \(key.stringValue); use " + names.joined(separator: ", "))
                }
                list[i] = try nested.decode(Axis.self, forKey: key)
            }
        }
        try axes(.linear, Self.linearNames, into: &linear)
        try axes(.angular, Self.angularNames, into: &angular)
    }

    /// Only what differs from the kind's own axes is written, so a plain
    /// hinge is its kind, its two bodies and its two frames.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encode(a, forKey: .a)
        try c.encodeIfPresent(b, forKey: .b)
        if frameA != .identity { try c.encode(frameA, forKey: .frameA) }
        if frameB != .identity { try c.encode(frameB, forKey: .frameB) }
        let preset = Self.defaults(kind)
        func axes(_ key: CodingKeys, _ names: [String], _ list: [Axis], _ usual: [Axis]) throws {
            guard list.count == 3, list != usual else { return }
            var nested = c.nestedContainer(keyedBy: AxisKey.self, forKey: key)
            for i in 0..<3 where list[i] != usual[i] { try nested.encode(list[i], forKey: AxisKey(stringValue: names[i])) }
        }
        try axes(.linear, Self.linearNames, linear, preset.linear)
        try axes(.angular, Self.angularNames, angular, preset.angular)
        try c.encodeIfPresent(drive, forKey: .drive)
        try c.encodeIfPresent(breakForce, forKey: .breakForce)
        try c.encodeIfPresent(breakTorque, forKey: .breakTorque)
        try c.encodeIfPresent(bond, forKey: .bond)
        try c.encodeIfPresent(bondDamage, forKey: .bondDamage)
        if collideConnected { try c.encode(true, forKey: .collideConnected) }
    }
}
