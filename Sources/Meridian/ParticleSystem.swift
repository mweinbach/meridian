import Foundation

/// Shape over which a `ParticleSystem` spawns particles in the owning entity's local space.
/// Note: `box(extents:)` takes full size `[width, height, depth]` (half-extents `extents * 0.5`).
/// `cone(angle:radius:)` takes a half-angle in radians around local `+Y` (`0...pi`) and base disc radius.
public enum ParticleEmitterShape: Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case point
        case sphere
        case box
        case cone
        case surfaceMesh
    }

    case point
    case sphere(radius: Float)
    case box(extents: V3)
    case cone(angle: Float, radius: Float)
    case surfaceMesh

    public var kind: Kind {
        switch self {
        case .point: .point
        case .sphere: .sphere
        case .box: .box
        case .cone: .cone
        case .surfaceMesh: .surfaceMesh
        }
    }
}

extension ParticleEmitterShape: Codable {
    private enum CodingKeys: String, CodingKey {
        case kind, radius, extents, angle
    }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let raw = try? single.decode(String.self) {
            switch raw {
            case Kind.point.rawValue: self = .point; return
            case Kind.surfaceMesh.rawValue: self = .surfaceMesh; return
            default: break
            }
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(Kind.self, forKey: .kind)
        switch kind {
        case .point:
            self = .point
        case .sphere:
            self = .sphere(radius: try c.decodeIfPresent(Float.self, forKey: .radius) ?? 0.5)
        case .box:
            self = .box(extents: try c.decodeIfPresent(V3.self, forKey: .extents) ?? V3(repeating: 1))
        case .cone:
            self = .cone(
                angle: try c.decodeIfPresent(Float.self, forKey: .angle) ?? 0.35,
                radius: try c.decodeIfPresent(Float.self, forKey: .radius) ?? 0.1
            )
        case .surfaceMesh:
            self = .surfaceMesh
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .point:
            try c.encode(Kind.point, forKey: .kind)
        case .sphere(let radius):
            try c.encode(Kind.sphere, forKey: .kind)
            try c.encode(radius, forKey: .radius)
        case .box(let extents):
            try c.encode(Kind.box, forKey: .kind)
            try c.encode(extents, forKey: .extents)
        case .cone(let angle, let radius):
            try c.encode(Kind.cone, forKey: .kind)
            try c.encode(angle, forKey: .angle)
            try c.encode(radius, forKey: .radius)
        case .surfaceMesh:
            try c.encode(Kind.surfaceMesh, forKey: .kind)
        }
    }
}

/// Simulation coordinate frame for a `ParticleSystem`.
public enum ParticleSpace: String, Codable, CaseIterable, Sendable {
    /// Particles detach from the emitter on spawn and travel in world space.
    case world
    /// Particles move and rotate rigidly with the owning entity.
    case local
}

/// Blending mode for rendered particles.
public enum ParticleBlend: String, Codable, CaseIterable, Sendable {
    /// Standard source-alpha blending (sorted back-to-front for billboards and translucent meshes).
    case alpha
    /// Additive blending scaled by alpha (order-independent; ideal for HDR sparks and embers).
    case additive
}

/// Collision response against terrain and static/rigid colliders.
public enum ParticleCollision: Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case none
        case bounce
        case kill
    }

    case none
    case bounce(restitution: Float, friction: Float)
    case kill

    public var kind: Kind {
        switch self {
        case .none: .none
        case .bounce: .bounce
        case .kill: .kill
        }
    }
}

extension ParticleCollision: Codable {
    private enum CodingKeys: String, CodingKey {
        case kind, restitution, friction
    }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let raw = try? single.decode(String.self) {
            switch raw {
            case Kind.none.rawValue: self = .none; return
            case Kind.kill.rawValue: self = .kill; return
            default: break
            }
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(Kind.self, forKey: .kind)
        switch kind {
        case .none:
            self = .none
        case .bounce:
            self = .bounce(
                restitution: try c.decodeIfPresent(Float.self, forKey: .restitution) ?? 0.5,
                friction: try c.decodeIfPresent(Float.self, forKey: .friction) ?? 0.2
            )
        case .kill:
            self = .kill
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .none:
            try c.encode(Kind.none, forKey: .kind)
        case .bounce(let restitution, let friction):
            try c.encode(Kind.bounce, forKey: .kind)
            try c.encode(restitution, forKey: .restitution)
            try c.encode(friction, forKey: .friction)
        case .kill:
            try c.encode(Kind.kill, forKey: .kind)
        }
    }
}

/// Geometry representation for rendered particles.
public enum ParticleRenderMode: Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case billboard
        case stretchedBillboard
        case mesh
    }

    /// Camera-facing quad rotated by the particle's spin angle.
    case billboard
    /// Camera-facing quad elongated along projected velocity.
    /// Length is `max(size, size * lengthScale + speed * speedScale)`.
    case stretchedBillboard(speedScale: Float, lengthScale: Float)
    /// Instanced registered mesh, procedural shape, or model asset.
    case mesh(shape: String)

    public var kind: Kind {
        switch self {
        case .billboard: .billboard
        case .stretchedBillboard: .stretchedBillboard
        case .mesh: .mesh
        }
    }
}

extension ParticleRenderMode: Codable {
    private enum CodingKeys: String, CodingKey {
        case kind, speedScale, lengthScale, shape
    }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let raw = try? single.decode(String.self) {
            if raw == Kind.billboard.rawValue { self = .billboard; return }
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(Kind.self, forKey: .kind)
        switch kind {
        case .billboard:
            self = .billboard
        case .stretchedBillboard:
            self = .stretchedBillboard(
                speedScale: try c.decodeIfPresent(Float.self, forKey: .speedScale) ?? 0.08,
                lengthScale: try c.decodeIfPresent(Float.self, forKey: .lengthScale) ?? 1.0
            )
        case .mesh:
            self = .mesh(shape: try c.decode(String.self, forKey: .shape))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .billboard:
            try c.encode(Kind.billboard, forKey: .kind)
        case .stretchedBillboard(let speedScale, let lengthScale):
            try c.encode(Kind.stretchedBillboard, forKey: .kind)
            try c.encode(speedScale, forKey: .speedScale)
            try c.encode(lengthScale, forKey: .lengthScale)
        case .mesh(let shape):
            try c.encode(Kind.mesh, forKey: .kind)
            try c.encode(shape, forKey: .shape)
        }
    }
}

/// Scheduled particle burst aligned to simulation `stepTick` (60 Hz fixed ticks).
public struct ParticleBurst: Codable, Equatable, Sendable {
    public var tick: Int
    public var count: Int
    /// Optional number of cycles (`>= 1`; `nil` means 1).
    public var cycles: Int?
    /// Optional ticks between cycles (`>= 1`; `nil` means 1 when `cycles > 1`).
    public var intervalTicks: Int?

    public init(tick: Int, count: Int, cycles: Int? = nil, intervalTicks: Int? = nil) {
        self.tick = tick
        self.count = count
        self.cycles = cycles
        self.intervalTicks = intervalTicks
    }

    private enum CodingKeys: String, CodingKey {
        case tick, count, cycles, intervalTicks
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(tick, forKey: .tick)
        try c.encode(count, forKey: .count)
        try c.encodeIfPresent(cycles, forKey: .cycles)
        try c.encodeIfPresent(intervalTicks, forKey: .intervalTicks)
    }
}

/// One keyframe stop on a scalar curve evaluated over normalized particle age `t` in `0...1`.
public struct ParticleScalarStop: Codable, Equatable, Sendable {
    public var t: Float
    public var value: Float

    public init(t: Float, value: Float) {
        self.t = t
        self.value = value
    }
}

/// One keyframe stop on a linear RGBA color curve evaluated over normalized particle age `t` in `0...1`.
/// RGB channels allow HDR radiance in `0...100`; alpha is in `0...1`.
public struct ParticleColorStop: Codable, Equatable, Sendable {
    public var t: Float
    public var color: V4

    public init(t: Float, color: V4) {
        self.t = t
        self.color = color
    }
}

/// Deterministic CPU-simulated, instanced particle emitter attached to an `Entity` via
/// `Entity.particles`. Transient live particle buffers are copied by `Game.fork()` and omitted
/// from saved scene JSON; on load or reset, optional `prewarmTicks` rebuilds the steady state.
public struct ParticleSystem: Codable, Equatable, Sendable {
    public static let maxParticlesRange: ClosedRange<Int> = 1...65_536
    public static let rateRange: ClosedRange<Float> = 0...100_000
    public static let lifetimeRange: ClosedRange<Float> = 0.01...600
    public static let speedRange: ClosedRange<Float> = 0...1_000
    public static let sizeRange: ClosedRange<Float> = 0...100
    public static let colorChannelRange: ClosedRange<Float> = 0...100
    public static let alphaRange: ClosedRange<Float> = 0...1
    public static let rotationSpeedRange: ClosedRange<Float> = -100...100
    public static let dragRange: ClosedRange<Float> = 0...100
    public static let gravityScaleRange: ClosedRange<Float> = -10...10
    public static let prewarmTicksRange: ClosedRange<Int> = 0...6_000
    public static let emitterExtentRange: ClosedRange<Float> = 0...10_000
    public static let coneAngleRange: ClosedRange<Float> = 0...Float.pi
    public static let speedScaleRange: ClosedRange<Float> = 0...10
    public static let lengthScaleRange: ClosedRange<Float> = 0.01...100
    public static let unitRange: ClosedRange<Float> = 0...1
    public static let maximumBursts = 256
    public static let maximumRampStops = 64

    public static let defaultSizeRamp: [ParticleScalarStop] = [
        ParticleScalarStop(t: 0.0, value: 0.16),
        ParticleScalarStop(t: 1.0, value: 0.03),
    ]

    public static let defaultColorRamp: [ParticleColorStop] = [
        ParticleColorStop(t: 0.0, color: V4(1.0, 0.88, 0.65, 1.0)),
        ParticleColorStop(t: 0.6, color: V4(1.0, 0.45, 0.15, 0.85)),
        ParticleColorStop(t: 1.0, color: V4(0.4, 0.12, 0.06, 0.0)),
    ]

    public var enabled: Bool
    public var maxParticles: Int
    public var shape: ParticleEmitterShape
    public var rate: Float
    public var bursts: [ParticleBurst]
    public var lifetimeMin: Float
    public var lifetimeMax: Float
    public var speedMin: Float
    public var speedMax: Float
    public var sizeRamp: [ParticleScalarStop]
    public var colorRamp: [ParticleColorStop]
    public var rotationSpeedMin: Float
    public var rotationSpeedMax: Float
    public var drag: Float
    public var gravityScale: Float
    public var space: ParticleSpace
    public var collision: ParticleCollision
    public var renderMode: ParticleRenderMode
    public var blend: ParticleBlend
    public var texture: String?
    public var seed: UInt64
    public var prewarmTicks: Int

    public init(
        enabled: Bool = true,
        maxParticles: Int = 1024,
        shape: ParticleEmitterShape = .cone(angle: 0.35, radius: 0.1),
        rate: Float = 40,
        bursts: [ParticleBurst] = [],
        lifetimeMin: Float = 0.8,
        lifetimeMax: Float = 1.6,
        speedMin: Float = 2.0,
        speedMax: Float = 5.0,
        sizeRamp: [ParticleScalarStop] = ParticleSystem.defaultSizeRamp,
        colorRamp: [ParticleColorStop] = ParticleSystem.defaultColorRamp,
        rotationSpeedMin: Float = 0,
        rotationSpeedMax: Float = 0,
        drag: Float = 0.2,
        gravityScale: Float = 1.0,
        space: ParticleSpace = .world,
        collision: ParticleCollision = .none,
        renderMode: ParticleRenderMode = .billboard,
        blend: ParticleBlend = .alpha,
        texture: String? = nil,
        seed: UInt64 = 1,
        prewarmTicks: Int = 0
    ) {
        self.enabled = enabled
        self.maxParticles = maxParticles
        self.shape = shape
        self.rate = rate
        self.bursts = bursts
        self.lifetimeMin = lifetimeMin
        self.lifetimeMax = lifetimeMax
        self.speedMin = speedMin
        self.speedMax = speedMax
        self.sizeRamp = sizeRamp
        self.colorRamp = colorRamp
        self.rotationSpeedMin = rotationSpeedMin
        self.rotationSpeedMax = rotationSpeedMax
        self.drag = drag
        self.gravityScale = gravityScale
        self.space = space
        self.collision = collision
        self.renderMode = renderMode
        self.blend = blend
        self.texture = texture
        self.seed = seed
        self.prewarmTicks = prewarmTicks
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, maxParticles, shape, rate, bursts
        case lifetimeMin, lifetimeMax, speedMin, speedMax
        case sizeRamp, colorRamp, rotationSpeedMin, rotationSpeedMax
        case drag, gravityScale, space, collision, renderMode, blend
        case texture, seed, prewarmTicks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            enabled: try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true,
            maxParticles: try c.decodeIfPresent(Int.self, forKey: .maxParticles) ?? 1024,
            shape: try c.decodeIfPresent(ParticleEmitterShape.self, forKey: .shape) ?? .cone(angle: 0.35, radius: 0.1),
            rate: try c.decodeIfPresent(Float.self, forKey: .rate) ?? 40,
            bursts: try c.decodeIfPresent([ParticleBurst].self, forKey: .bursts) ?? [],
            lifetimeMin: try c.decodeIfPresent(Float.self, forKey: .lifetimeMin) ?? 0.8,
            lifetimeMax: try c.decodeIfPresent(Float.self, forKey: .lifetimeMax) ?? 1.6,
            speedMin: try c.decodeIfPresent(Float.self, forKey: .speedMin) ?? 2.0,
            speedMax: try c.decodeIfPresent(Float.self, forKey: .speedMax) ?? 5.0,
            sizeRamp: try c.decodeIfPresent([ParticleScalarStop].self, forKey: .sizeRamp) ?? Self.defaultSizeRamp,
            colorRamp: try c.decodeIfPresent([ParticleColorStop].self, forKey: .colorRamp) ?? Self.defaultColorRamp,
            rotationSpeedMin: try c.decodeIfPresent(Float.self, forKey: .rotationSpeedMin) ?? 0,
            rotationSpeedMax: try c.decodeIfPresent(Float.self, forKey: .rotationSpeedMax) ?? 0,
            drag: try c.decodeIfPresent(Float.self, forKey: .drag) ?? 0.2,
            gravityScale: try c.decodeIfPresent(Float.self, forKey: .gravityScale) ?? 1.0,
            space: try c.decodeIfPresent(ParticleSpace.self, forKey: .space) ?? .world,
            collision: try c.decodeIfPresent(ParticleCollision.self, forKey: .collision) ?? .none,
            renderMode: try c.decodeIfPresent(ParticleRenderMode.self, forKey: .renderMode) ?? .billboard,
            blend: try c.decodeIfPresent(ParticleBlend.self, forKey: .blend) ?? .alpha,
            texture: try c.decodeIfPresent(String.self, forKey: .texture),
            seed: try c.decodeIfPresent(UInt64.self, forKey: .seed) ?? 1,
            prewarmTicks: try c.decodeIfPresent(Int.self, forKey: .prewarmTicks) ?? 0
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(maxParticles, forKey: .maxParticles)
        try c.encode(shape, forKey: .shape)
        try c.encode(rate, forKey: .rate)
        if !bursts.isEmpty { try c.encode(bursts, forKey: .bursts) }
        try c.encode(lifetimeMin, forKey: .lifetimeMin)
        try c.encode(lifetimeMax, forKey: .lifetimeMax)
        try c.encode(speedMin, forKey: .speedMin)
        try c.encode(speedMax, forKey: .speedMax)
        try c.encode(sizeRamp, forKey: .sizeRamp)
        try c.encode(colorRamp, forKey: .colorRamp)
        try c.encode(rotationSpeedMin, forKey: .rotationSpeedMin)
        try c.encode(rotationSpeedMax, forKey: .rotationSpeedMax)
        try c.encode(drag, forKey: .drag)
        try c.encode(gravityScale, forKey: .gravityScale)
        try c.encode(space, forKey: .space)
        try c.encode(collision, forKey: .collision)
        try c.encode(renderMode, forKey: .renderMode)
        try c.encode(blend, forKey: .blend)
        try c.encodeIfPresent(texture, forKey: .texture)
        try c.encode(seed, forKey: .seed)
        try c.encode(prewarmTicks, forKey: .prewarmTicks)
    }

    /// Returns a human-readable validation error naming field, problem, and allowed range, or `nil` when valid.
    public var fault: String? {
        guard Self.maxParticlesRange.contains(maxParticles) else {
            return "particles maxParticles is \(maxParticles); expected 1...65536"
        }
        guard rate.isFinite && Self.rateRange.contains(rate) else {
            return "particles rate is \(rate); expected finite value in 0...100000"
        }
        switch shape {
        case .point, .surfaceMesh:
            break
        case .sphere(let radius):
            guard radius.isFinite && Self.emitterExtentRange.contains(radius) else {
                return "particles shape.radius is \(radius); expected finite value in 0...10000"
            }
        case .box(let extents):
            for i in 0..<3 {
                let axis = ["x", "y", "z"][i]
                guard extents[i].isFinite && Self.emitterExtentRange.contains(extents[i]) else {
                    return "particles shape.extents.\(axis) is \(extents[i]); expected finite value in 0...10000"
                }
            }
        case .cone(let angle, let radius):
            guard angle.isFinite && Self.coneAngleRange.contains(angle) else {
                return "particles shape.angle is \(angle); expected finite radians in 0...\(Float.pi)"
            }
            guard radius.isFinite && Self.emitterExtentRange.contains(radius) else {
                return "particles shape.radius is \(radius); expected finite value in 0...10000"
            }
        }
        guard bursts.count <= Self.maximumBursts else {
            return "particles bursts has \(bursts.count) entries; maximum is \(Self.maximumBursts)"
        }
        for (i, burst) in bursts.enumerated() {
            guard burst.tick >= 0 else {
                return "particles bursts[\(i)].tick is \(burst.tick); expected >= 0"
            }
            guard Self.maxParticlesRange.contains(burst.count) else {
                return "particles bursts[\(i)].count is \(burst.count); expected 1...65536"
            }
            if let cycles = burst.cycles, cycles < 1 {
                return "particles bursts[\(i)].cycles is \(cycles); expected >= 1"
            }
            if let interval = burst.intervalTicks, interval < 1 {
                return "particles bursts[\(i)].intervalTicks is \(interval); expected >= 1"
            }
        }
        guard lifetimeMin.isFinite && Self.lifetimeRange.contains(lifetimeMin) else {
            return "particles lifetimeMin is \(lifetimeMin); expected finite value in 0.01...600"
        }
        guard lifetimeMax.isFinite && Self.lifetimeRange.contains(lifetimeMax) else {
            return "particles lifetimeMax is \(lifetimeMax); expected finite value in 0.01...600"
        }
        guard lifetimeMin <= lifetimeMax else {
            return "particles lifetimeMin (\(lifetimeMin)) must be <= lifetimeMax (\(lifetimeMax))"
        }
        guard speedMin.isFinite && Self.speedRange.contains(speedMin) else {
            return "particles speedMin is \(speedMin); expected finite value in 0...1000"
        }
        guard speedMax.isFinite && Self.speedRange.contains(speedMax) else {
            return "particles speedMax is \(speedMax); expected finite value in 0...1000"
        }
        guard speedMin <= speedMax else {
            return "particles speedMin (\(speedMin)) must be <= speedMax (\(speedMax))"
        }
        guard !sizeRamp.isEmpty && sizeRamp.count <= Self.maximumRampStops else {
            return "particles sizeRamp has \(sizeRamp.count) stops; expected 1...\(Self.maximumRampStops)"
        }
        for (i, stop) in sizeRamp.enumerated() {
            guard stop.t.isFinite && Self.unitRange.contains(stop.t) else {
                return "particles sizeRamp[\(i)].t is \(stop.t); expected finite value in 0...1"
            }
            guard stop.value.isFinite && Self.sizeRange.contains(stop.value) else {
                return "particles sizeRamp[\(i)].value is \(stop.value); expected finite value in 0...100"
            }
        }
        guard !colorRamp.isEmpty && colorRamp.count <= Self.maximumRampStops else {
            return "particles colorRamp has \(colorRamp.count) stops; expected 1...\(Self.maximumRampStops)"
        }
        for (i, stop) in colorRamp.enumerated() {
            guard stop.t.isFinite && Self.unitRange.contains(stop.t) else {
                return "particles colorRamp[\(i)].t is \(stop.t); expected finite value in 0...1"
            }
            for ch in 0..<3 {
                let label = ["r", "g", "b"][ch]
                guard stop.color[ch].isFinite && Self.colorChannelRange.contains(stop.color[ch]) else {
                    return "particles colorRamp[\(i)].color.\(label) is \(stop.color[ch]); expected finite value in 0...100"
                }
            }
            guard stop.color.w.isFinite && Self.alphaRange.contains(stop.color.w) else {
                return "particles colorRamp[\(i)].color.a is \(stop.color.w); expected finite value in 0...1"
            }
        }
        guard rotationSpeedMin.isFinite && Self.rotationSpeedRange.contains(rotationSpeedMin) else {
            return "particles rotationSpeedMin is \(rotationSpeedMin); expected finite value in -100...100"
        }
        guard rotationSpeedMax.isFinite && Self.rotationSpeedRange.contains(rotationSpeedMax) else {
            return "particles rotationSpeedMax is \(rotationSpeedMax); expected finite value in -100...100"
        }
        guard rotationSpeedMin <= rotationSpeedMax else {
            return "particles rotationSpeedMin (\(rotationSpeedMin)) must be <= rotationSpeedMax (\(rotationSpeedMax))"
        }
        guard drag.isFinite && Self.dragRange.contains(drag) else {
            return "particles drag is \(drag); expected finite value in 0...100"
        }
        guard gravityScale.isFinite && Self.gravityScaleRange.contains(gravityScale) else {
            return "particles gravityScale is \(gravityScale); expected finite value in -10...10"
        }
        switch collision {
        case .none, .kill:
            break
        case .bounce(let restitution, let friction):
            guard restitution.isFinite && Self.unitRange.contains(restitution) else {
                return "particles collision.restitution is \(restitution); expected finite value in 0...1"
            }
            guard friction.isFinite && Self.unitRange.contains(friction) else {
                return "particles collision.friction is \(friction); expected finite value in 0...1"
            }
        }
        switch renderMode {
        case .billboard:
            break
        case .stretchedBillboard(let speedScale, let lengthScale):
            guard speedScale.isFinite && Self.speedScaleRange.contains(speedScale) else {
                return "particles renderMode.speedScale is \(speedScale); expected finite value in 0...10"
            }
            guard lengthScale.isFinite && Self.lengthScaleRange.contains(lengthScale) else {
                return "particles renderMode.lengthScale is \(lengthScale); expected finite value in 0.01...100"
            }
        case .mesh(let shape):
            guard !shape.isEmpty else {
                return "particles renderMode.shape must be a nonempty registered mesh, shape, or model name"
            }
        }
        if let texture, texture.isEmpty {
            return "particles texture must be nil or a nonempty registered texture name"
        }
        guard Self.prewarmTicksRange.contains(prewarmTicks) else {
            return "particles prewarmTicks is \(prewarmTicks); expected 0...6000"
        }
        return nil
    }

    public func validate(for entityID: String) throws {
        if let reason = fault {
            throw SceneError.invalidEntity(entityID, reason: reason)
        }
    }

    func validateAssets(for entityID: String, in assets: Assets) throws {
        if case .mesh(let shape) = renderMode {
            guard assets.meshes[shape] != nil || assets.models[shape] != nil else {
                throw SceneError.missingAsset(shape)
            }
        }
        if let texture {
            guard assets.textures[texture] != nil else {
                throw SceneError.missingAsset(texture)
            }
        }
    }

    /// Deterministically sorted scalar ramp (ties preserve authored order).
    func sortedSizeRamp() -> [ParticleScalarStop] {
        guard sizeRamp.count > 1 else { return sizeRamp }
        return sizeRamp.enumerated()
            .sorted { $0.element.t == $1.element.t ? $0.offset < $1.offset : $0.element.t < $1.element.t }
            .map(\.element)
    }

    /// Deterministically sorted color ramp (ties preserve authored order).
    func sortedColorRamp() -> [ParticleColorStop] {
        guard colorRamp.count > 1 else { return colorRamp }
        return colorRamp.enumerated()
            .sorted { $0.element.t == $1.element.t ? $0.offset < $1.offset : $0.element.t < $1.element.t }
            .map(\.element)
    }

    @inline(__always)
    static func sampleScalar(_ u: Float, stops: [ParticleScalarStop]) -> Float {
        guard let first = stops.first else { return 0 }
        let n = stops.count
        if n == 1 || u <= first.t { return first.value }
        let last = stops[n - 1]
        if u >= last.t { return last.value }
        var i = 1
        while i < n && stops[i].t < u { i += 1 }
        let a = stops[i - 1], b = stops[i]
        let span = b.t - a.t
        let f: Float = span > 1e-7 ? (u - a.t) / span : 0
        return a.value + (b.value - a.value) * f
    }

    @inline(__always)
    static func sampleColor(_ u: Float, stops: [ParticleColorStop]) -> V4 {
        guard let first = stops.first else { return V4(1, 1, 1, 1) }
        let n = stops.count
        if n == 1 || u <= first.t { return first.color }
        let last = stops[n - 1]
        if u >= last.t { return last.color }
        var i = 1
        while i < n && stops[i].t < u { i += 1 }
        let a = stops[i - 1], b = stops[i]
        let span = b.t - a.t
        let f: Float = span > 1e-7 ? (u - a.t) / span : 0
        let delta = b.color - a.color
        return a.color + delta * f
    }
}

/// Diagnostic summary for one `ParticleSystem` entity.
public struct ParticleReport: Codable, Equatable, Sendable {
    public let name: String
    public let enabled: Bool
    public let aliveCount: Int
    public let maxParticles: Int
    public let totalSpawned: UInt64
    public let totalKilled: UInt64
    public let stepTick: Int
    public let seed: UInt64
    public let boundsMin: D3?
    public let boundsMax: D3?
    public let centroid: D3?
    public let maxSpeed: Float
    public let meanAge: Float
    public let renderMode: String
    public let blend: ParticleBlend
    public let space: ParticleSpace

    public init(
        name: String,
        enabled: Bool,
        aliveCount: Int,
        maxParticles: Int,
        totalSpawned: UInt64,
        totalKilled: UInt64,
        stepTick: Int,
        seed: UInt64,
        boundsMin: D3?,
        boundsMax: D3?,
        centroid: D3?,
        maxSpeed: Float,
        meanAge: Float,
        renderMode: String,
        blend: ParticleBlend,
        space: ParticleSpace
    ) {
        self.name = name
        self.enabled = enabled
        self.aliveCount = aliveCount
        self.maxParticles = maxParticles
        self.totalSpawned = totalSpawned
        self.totalKilled = totalKilled
        self.stepTick = stepTick
        self.seed = seed
        self.boundsMin = boundsMin
        self.boundsMax = boundsMax
        self.centroid = centroid
        self.maxSpeed = maxSpeed
        self.meanAge = meanAge
        self.renderMode = renderMode
        self.blend = blend
        self.space = space
    }
}
