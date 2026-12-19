import Foundation

/// Spatial force field behavior attached to an `Entity` via `Entity.forceField`.
public enum ForceFieldKind: String, Codable, CaseIterable, Sendable {
    /// Directional flow along the entity's local forward axis (`-basis.z`, matching `Camera.forward`).
    case wind
    /// Radial push away from (`strength > 0`) or pull toward (`strength < 0`) the entity center.
    case point
    /// Tangential swirl about the entity's local `+Y` axis, with optional radial `inflow` and axial `lift`.
    case vortex
    /// Deterministic 3D divergence-free curl-noise vector field driven by `noiseFrequency`, `noiseSpeed`, and `seed`.
    case turbulence
    /// Linear velocity damping opposing velocity (`strength >= 0`). Clamped per substep so velocity never reverses.
    case drag
}

/// Interpretation of `ForceField.strength`.
public enum ForceFieldMode: String, Codable, CaseIterable, Sendable {
    /// `strength` is acceleration in m/s² (multiplied by body mass to yield Newtons).
    /// For `drag`, `strength` is a linear damping rate in 1/s.
    case acceleration
    /// `strength` is force in Newtons (independent of mass).
    /// For `drag`, `strength` is a linear damping coefficient in N·s/m.
    case force
}

/// Distance attenuation curve of a `ForceField`.
public enum ForceFalloff: String, Codable, CaseIterable, Sendable {
    /// Constant weight 1 everywhere inside the field volume.
    case none
    /// Linearly falls from 1 at `minDistance` to 0 at the cutoff distance (`maxDistance`, or 5 m for sphere, or box half-diagonal).
    case linear
    /// Regularized inverse-square: `minDistance² / (r² + minDistance²)`, equal to 1 at `r = 0` and finite everywhere.
    case inverseSquare
}

/// Bounding volume restricting where a `ForceField` acts.
public enum ForceFieldShape: String, Codable, CaseIterable, Sendable {
    /// Everywhere (optionally bounded by `maxDistance` from the entity origin).
    case infinite
    /// Sphere centered on the entity with radius `maxDistance` (default 5 m).
    case sphere
    /// Oriented box centered on the entity whose half-extents are `entity.scale * 0.5` in local space.
    case box
}

/// A deterministic 3D force field positioned and oriented by its owning `Entity`.
/// Optional fields are omitted from saved JSON when `nil`.
public struct ForceField: Codable, Equatable, Sendable {
    public static let strengthRange: ClosedRange<Double> = -1e6...1e6
    public static let distanceRange: ClosedRange<Double> = 0.001...1e6
    public static let noiseRange: ClosedRange<Float> = 0...2
    public static let frequencyRange: ClosedRange<Float> = 0.01...20
    public static let speedRange: ClosedRange<Float> = 0...20
    public static let vortexFactorRange: ClosedRange<Float> = -5...5

    public var kind: ForceFieldKind
    /// Field magnitude (-1e6...1e6; must be >= 0 for `drag`).
    /// Units depend on `mode`: m/s² (1/s for `drag`) in `.acceleration` mode, or N (N·s/m for `drag`) in `.force` mode.
    public var strength: Double
    /// How `strength` scales with mass (default `.acceleration`).
    public var mode: ForceFieldMode?
    public var falloff: ForceFalloff
    /// Regularization / inner distance in meters (0.001...1e6, default 0.1).
    public var minDistance: Double?
    /// Outer cutoff distance in meters (0.001...1e6, default nil = infinite; sphere radius defaults to 5 m).
    public var maxDistance: Double?
    public var shape: ForceFieldShape
    /// Optional gust amplitude for `wind` (0...2, default 0).
    public var noise: Float?
    /// Spatial frequency of `wind` gust or `turbulence` noise in 1/m (0.01...20, default 0.5).
    public var noiseFrequency: Float?
    /// Temporal evolution speed of `wind` gust or `turbulence` noise in 1/s (0...20, default 1.0).
    public var noiseSpeed: Float?
    /// Inward radial pull factor for `vortex` (-5...5, default 0; positive pulls inward toward local `+Y`).
    public var inflow: Float?
    /// Axial lift factor for `vortex` (-5...5, default 0; positive pushes along local `+Y`).
    public var lift: Float?
    /// Deterministic RNG/lattice seed for `wind` noise and `turbulence` (default 1).
    public var seed: UInt32?
    /// Whether the field affects dynamic rigid bodies (default `true`).
    public var affectRigid: Bool?
    /// Whether the field affects non-pinned deformable particles (default `true`).
    public var affectDeformable: Bool?
    /// Whether the field is active (default `true`).
    public var enabled: Bool?

    public init(
        kind: ForceFieldKind = .wind,
        strength: Double = 10,
        mode: ForceFieldMode? = nil,
        falloff: ForceFalloff = .none,
        minDistance: Double? = nil,
        maxDistance: Double? = nil,
        shape: ForceFieldShape = .infinite,
        noise: Float? = nil,
        noiseFrequency: Float? = nil,
        noiseSpeed: Float? = nil,
        inflow: Float? = nil,
        lift: Float? = nil,
        seed: UInt32? = nil,
        affectRigid: Bool? = nil,
        affectDeformable: Bool? = nil,
        enabled: Bool? = nil
    ) {
        self.kind = kind
        self.strength = strength
        self.mode = mode
        self.falloff = falloff
        self.minDistance = minDistance
        self.maxDistance = maxDistance
        self.shape = shape
        self.noise = noise
        self.noiseFrequency = noiseFrequency
        self.noiseSpeed = noiseSpeed
        self.inflow = inflow
        self.lift = lift
        self.seed = seed
        self.affectRigid = affectRigid
        self.affectDeformable = affectDeformable
        self.enabled = enabled
    }

    private enum CodingKeys: String, CodingKey {
        case kind, strength, mode, falloff, minDistance, maxDistance, shape
        case noise, noiseFrequency, noiseSpeed, inflow, lift, seed
        case affectRigid, affectDeformable, enabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            kind: try c.decode(ForceFieldKind.self, forKey: .kind),
            strength: try c.decodeIfPresent(Double.self, forKey: .strength) ?? 10,
            mode: try c.decodeIfPresent(ForceFieldMode.self, forKey: .mode),
            falloff: try c.decodeIfPresent(ForceFalloff.self, forKey: .falloff) ?? .none,
            minDistance: try c.decodeIfPresent(Double.self, forKey: .minDistance),
            maxDistance: try c.decodeIfPresent(Double.self, forKey: .maxDistance),
            shape: try c.decodeIfPresent(ForceFieldShape.self, forKey: .shape) ?? .infinite,
            noise: try c.decodeIfPresent(Float.self, forKey: .noise),
            noiseFrequency: try c.decodeIfPresent(Float.self, forKey: .noiseFrequency),
            noiseSpeed: try c.decodeIfPresent(Float.self, forKey: .noiseSpeed),
            inflow: try c.decodeIfPresent(Float.self, forKey: .inflow),
            lift: try c.decodeIfPresent(Float.self, forKey: .lift),
            seed: try c.decodeIfPresent(UInt32.self, forKey: .seed),
            affectRigid: try c.decodeIfPresent(Bool.self, forKey: .affectRigid),
            affectDeformable: try c.decodeIfPresent(Bool.self, forKey: .affectDeformable),
            enabled: try c.decodeIfPresent(Bool.self, forKey: .enabled)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encode(strength, forKey: .strength)
        try c.encodeIfPresent(mode, forKey: .mode)
        try c.encode(falloff, forKey: .falloff)
        try c.encodeIfPresent(minDistance, forKey: .minDistance)
        try c.encodeIfPresent(maxDistance, forKey: .maxDistance)
        try c.encode(shape, forKey: .shape)
        try c.encodeIfPresent(noise, forKey: .noise)
        try c.encodeIfPresent(noiseFrequency, forKey: .noiseFrequency)
        try c.encodeIfPresent(noiseSpeed, forKey: .noiseSpeed)
        try c.encodeIfPresent(inflow, forKey: .inflow)
        try c.encodeIfPresent(lift, forKey: .lift)
        try c.encodeIfPresent(seed, forKey: .seed)
        try c.encodeIfPresent(affectRigid, forKey: .affectRigid)
        try c.encodeIfPresent(affectDeformable, forKey: .affectDeformable)
        try c.encodeIfPresent(enabled, forKey: .enabled)
    }

    public var resolvedMode: ForceFieldMode { mode ?? .acceleration }
    public var resolvedMinDistance: Double { minDistance ?? 0.1 }
    public var resolvedSphereRadius: Double { maxDistance ?? 5.0 }
    public var resolvedNoise: Float { noise ?? 0 }
    public var resolvedNoiseFrequency: Float { noiseFrequency ?? 0.5 }
    public var resolvedNoiseSpeed: Float { noiseSpeed ?? 1.0 }
    public var resolvedInflow: Float { inflow ?? 0 }
    public var resolvedLift: Float { lift ?? 0 }
    public var resolvedSeed: UInt32 { seed ?? 1 }
    public var isEnabled: Bool { enabled != false }
    public var affectsRigid: Bool { affectRigid != false }
    public var affectsDeformable: Bool { affectDeformable != false }

    public var isTimeVarying: Bool {
        switch kind {
        case .turbulence: return resolvedNoiseSpeed > 0
        case .wind: return resolvedNoise > 0 && resolvedNoiseSpeed > 0
        case .point, .vortex, .drag: return false
        }
    }

    public var fault: String? {
        guard strength.isFinite && Self.strengthRange.contains(strength) else {
            return "forceField strength is \(strength); expected -1e6...1e6"
        }
        if kind == .drag && strength < 0 {
            return "forceField strength must be >= 0 for drag"
        }
        let minD = resolvedMinDistance
        if let explicitMin = minDistance {
            guard explicitMin.isFinite && Self.distanceRange.contains(explicitMin) else {
                return "forceField minDistance is \(explicitMin); expected 0.001...1e6 m"
            }
        }
        if let explicitMax = maxDistance {
            guard explicitMax.isFinite && Self.distanceRange.contains(explicitMax) else {
                return "forceField maxDistance is \(explicitMax); expected 0.001...1e6 m"
            }
            guard explicitMax >= minD else {
                return "forceField maxDistance (\(explicitMax)) must be >= minDistance (\(minD))"
            }
        }
        if let noise {
            guard noise.isFinite && Self.noiseRange.contains(noise) else {
                return "forceField noise is \(noise); expected 0...2"
            }
        }
        if let noiseFrequency {
            guard noiseFrequency.isFinite && Self.frequencyRange.contains(noiseFrequency) else {
                return "forceField noiseFrequency is \(noiseFrequency); expected 0.01...20"
            }
        }
        if let noiseSpeed {
            guard noiseSpeed.isFinite && Self.speedRange.contains(noiseSpeed) else {
                return "forceField noiseSpeed is \(noiseSpeed); expected 0...20"
            }
        }
        if let inflow {
            guard inflow.isFinite && Self.vortexFactorRange.contains(inflow) else {
                return "forceField inflow is \(inflow); expected -5...5"
            }
        }
        if let lift {
            guard lift.isFinite && Self.vortexFactorRange.contains(lift) else {
                return "forceField lift is \(lift); expected -5...5"
            }
        }
        return nil
    }

    public func validate(for entityID: String) throws {
        if let reason = fault {
            throw SceneError.invalidEntity(entityID, reason: reason)
        }
    }

    /// Evaluate the instantaneous force (in Newtons) exerted by this field on a particle at
    /// `point` moving at `velocity` with `mass`, given its owning entity's world transform.
    /// Always finite and deterministic; returns `.zero` when disabled or outside the field volume.
    public func sample(at point: D3, velocity: D3, mass: Double, entity: Entity, time: Double) -> D3 {
        let evaluated = EvaluatedForceField(id: entity.id, field: self, entity: entity)
        return Self.netForce([evaluated], at: point, velocity: velocity, mass: mass, time: time, dt: nil)
    }

    /// Evaluate combined force in Newtons across an ordered slice of active fields.
    /// When `dt` is provided (> 0), total linear drag deceleration is clamped to `1 / dt`
    /// so drag never reverses velocity in a single substep.
    static func netForce(
        _ fields: [EvaluatedForceField],
        at point: D3,
        velocity: D3,
        mass: Double,
        time: Double,
        dt: Double?
    ) -> D3 {
        guard !fields.isEmpty && mass.isFinite && mass > 0 else { return .zero }
        var total = D3.zero
        var dragRate = 0.0

        for entry in fields {
            let field = entry.field
            guard field.isEnabled && field.strength != 0 else { continue }
            guard let weight = field.attenuation(at: point, entry: entry), weight > 0 else { continue }

            let isAccel = field.resolvedMode == .acceleration
            if field.kind == .drag {
                let coeff = max(0.0, field.strength) * weight
                dragRate += isAccel ? coeff : coeff / mass
                continue
            }

            let delta = point - entry.position
            let direction: D3
            switch field.kind {
            case .wind:
                var dir = -entry.basis.z
                let amp = Double(field.resolvedNoise)
                if amp > 0 {
                    let freq = Double(field.resolvedNoiseFrequency)
                    let speed = Double(field.resolvedNoiseSpeed)
                    let gust = Self.valueNoiseVector(point * freq + D3(0, 0, time * speed), seed: field.resolvedSeed)
                    dir += gust * amp
                }
                direction = dir

            case .point:
                let r = delta.norm
                if r > 1e-12 {
                    direction = delta / r
                } else {
                    direction = .zero
                }

            case .vortex:
                let axis = entry.basis.y
                let axial = axis * delta.projected(on: axis)
                let radial = delta - axial
                let rLen = radial.norm
                let radialDir = rLen > 1e-12 ? radial / rLen : .zero
                let tangent = axis.crossed(with: radialDir)
                let inflow = Double(field.resolvedInflow)
                let lift = Double(field.resolvedLift)
                direction = tangent - radialDir * inflow + axis * lift

            case .turbulence:
                let freq = Double(field.resolvedNoiseFrequency)
                let speed = Double(field.resolvedNoiseSpeed)
                let sampleP = point * freq + D3(time * speed * 0.73, time * speed * 0.41, time * speed * 0.59)
                direction = Self.curlNoise(sampleP, seed: field.resolvedSeed)

            case .drag:
                direction = .zero
            }

            let scale = isAccel ? mass : 1.0
            let contribution = direction * (field.strength * weight * scale)
            if contribution.x.isFinite && contribution.y.isFinite && contribution.z.isFinite {
                total += contribution
            }
        }

        if dragRate > 0 {
            let clampedRate: Double
            if let dt, dt > 0 {
                clampedRate = min(dragRate, 1.0 / dt)
            } else {
                clampedRate = dragRate
            }
            let dragForce = -velocity * (clampedRate * mass)
            if dragForce.x.isFinite && dragForce.y.isFinite && dragForce.z.isFinite {
                total += dragForce
            }
        }

        guard total.x.isFinite && total.y.isFinite && total.z.isFinite else { return .zero }
        return total
    }

    private func attenuation(at point: D3, entry: EvaluatedForceField) -> Double? {
        let delta = point - entry.position
        let rSq = delta.projected(on: delta)
        guard rSq.isFinite else { return nil }
        let r = rSq.squareRoot()

        let cutoff: Double?
        switch shape {
        case .infinite:
            if let maxD = maxDistance, r > maxD { return nil }
            cutoff = maxDistance
        case .sphere:
            let radius = resolvedSphereRadius
            if r > radius { return nil }
            cutoff = radius
        case .box:
            let local = entry.basis.inverse(delta)
            let half = entry.scale * 0.5
            if abs(local.x) > half.x || abs(local.y) > half.y || abs(local.z) > half.z { return nil }
            if let maxD = maxDistance, r > maxD { return nil }
            cutoff = maxDistance ?? half.norm
        }

        let minD = resolvedMinDistance
        switch falloff {
        case .none:
            return 1.0
        case .linear:
            guard let cutoff else { return 1.0 }
            if cutoff <= minD { return r <= minD ? 1.0 : 0.0 }
            if r <= minD { return 1.0 }
            return max(0.0, 1.0 - (r - minD) / (cutoff - minD))
        case .inverseSquare:
            let m2 = minD * minD
            return m2 / (rSq + m2)
        }
    }

    // MARK: - Deterministic Cross-Platform 3D Noise (Integer Hash + Quintic Hermite)

    private static func hashLattice(_ x: Int64, _ y: Int64, _ z: Int64, seed: UInt64) -> Double {
        var h = seed
        h ^= UInt64(bitPattern: x) &* 0x9E37_79B9_7F4A_7C15
        h ^= UInt64(bitPattern: y) &* 0xBF58_476D_1CE4_E5B9
        h ^= UInt64(bitPattern: z) &* 0x94D0_49BB_1331_11EB
        h = (h ^ (h >> 30)) &* 0xBF58_476D_1CE4_E5B9
        h = (h ^ (h >> 27)) &* 0x94D0_49BB_1331_11EB
        h ^= (h >> 31)
        // Map to [-1, 1).
        return Double(h >> 11) * (2.0 / 9_007_199_254_740_992.0) - 1.0
    }

    private static func fade(_ t: Double) -> (value: Double, deriv: Double) {
        let t2 = t * t
        let t3 = t2 * t
        let val = t3 * (t * (t * 6.0 - 15.0) + 10.0)
        let drv = 30.0 * t2 * (t * (t - 2.0) + 1.0)
        return (val, drv)
    }

    private static func valueNoiseWithDeriv(_ p: D3, seed: UInt64) -> (value: Double, grad: D3) {
        let px = min(1e15, max(-1e15, p.x.isFinite ? p.x : 0))
        let py = min(1e15, max(-1e15, p.y.isFinite ? p.y : 0))
        let pz = min(1e15, max(-1e15, p.z.isFinite ? p.z : 0))
        let fx = px.rounded(.down), fy = py.rounded(.down), fz = pz.rounded(.down)
        let ix = Int64(fx), iy = Int64(fy), iz = Int64(fz)
        let tx = px - fx, ty = py - fy, tz = pz - fz
        let (u, du) = fade(tx)
        let (v, dv) = fade(ty)
        let (w, dw) = fade(tz)

        let c000 = hashLattice(ix, iy, iz, seed: seed)
        let c100 = hashLattice(ix &+ 1, iy, iz, seed: seed)
        let c010 = hashLattice(ix, iy &+ 1, iz, seed: seed)
        let c110 = hashLattice(ix &+ 1, iy &+ 1, iz, seed: seed)
        let c001 = hashLattice(ix, iy, iz &+ 1, seed: seed)
        let c101 = hashLattice(ix &+ 1, iy, iz &+ 1, seed: seed)
        let c011 = hashLattice(ix, iy &+ 1, iz &+ 1, seed: seed)
        let c111 = hashLattice(ix &+ 1, iy &+ 1, iz &+ 1, seed: seed)

        let x00 = c000 + (c100 - c000) * u
        let x10 = c010 + (c110 - c010) * u
        let x01 = c001 + (c101 - c001) * u
        let x11 = c011 + (c111 - c011) * u

        let y0 = x00 + (x10 - x00) * v
        let y1 = x01 + (x11 - x01) * v
        let value = y0 + (y1 - y0) * w

        let dx00 = c100 - c000
        let dx10 = c110 - c010
        let dx01 = c101 - c001
        let dx11 = c111 - c011
        let dx0 = dx00 + (dx10 - dx00) * v
        let dx1 = dx01 + (dx11 - dx01) * v
        let gx = (dx0 + (dx1 - dx0) * w) * du

        let dy0 = x10 - x00
        let dy1 = x11 - x01
        let gy = (dy0 + (dy1 - dy0) * w) * dv

        let gz = (y1 - y0) * dw
        return (value, D3(gx, gy, gz))
    }

    private static func valueNoiseVector(_ p: D3, seed: UInt32) -> D3 {
        let base = UInt64(seed) &+ 0xA076_1D64_78BD_642F
        let nx = valueNoiseWithDeriv(p, seed: base).value
        let ny = valueNoiseWithDeriv(p + D3(31.7, 17.3, 47.1), seed: base &+ 1).value
        let nz = valueNoiseWithDeriv(p + D3(73.1, 59.9, 11.3), seed: base &+ 2).value
        return D3(nx, ny, nz)
    }

    /// Divergence-free curl of a 3-component scalar potential (scaled so typical magnitude is ~1).
    private static func curlNoise(_ p: D3, seed: UInt32) -> D3 {
        let base = UInt64(seed) &+ 0xE703_7ED1_A0B4_28DB
        let psiX = valueNoiseWithDeriv(p, seed: base).grad
        let psiY = valueNoiseWithDeriv(p + D3(37.2, 91.7, 14.5), seed: base &+ 1).grad
        let psiZ = valueNoiseWithDeriv(p + D3(63.9, 21.4, 83.1), seed: base &+ 2).grad
        let cx = psiZ.y - psiY.z
        let cy = psiX.z - psiZ.x
        let cz = psiY.x - psiX.y
        return D3(cx, cy, cz)
    }
}

/// Pre-resolved force field snapshot used during rigid and deformable substeps
/// to avoid dictionary lookups or repeated basis construction.
struct EvaluatedForceField: Sendable {
    let id: String
    let field: ForceField
    let position: D3
    let basis: Basis
    let scale: D3

    init(id: String, field: ForceField, entity: Entity) {
        self.id = id
        self.field = field
        self.position = entity.position
        self.basis = Basis(entity)
        self.scale = D3(entity.scale)
    }

    func mix(into digest: inout DeformableDigest) {
        digest.add(id)
        digest.add(field.kind.rawValue)
        digest.add(field.strength)
        digest.add(field.resolvedMode.rawValue)
        digest.add(field.falloff.rawValue)
        digest.add(field.shape.rawValue)
        digest.add(field.resolvedMinDistance)
        digest.add(field.maxDistance ?? -1.0)
        digest.add(Double(field.resolvedNoise))
        digest.add(Double(field.resolvedNoiseFrequency))
        digest.add(Double(field.resolvedNoiseSpeed))
        digest.add(Double(field.resolvedInflow))
        digest.add(Double(field.resolvedLift))
        digest.add(UInt64(field.resolvedSeed))
        digest.add(position)
        digest.add(basis.x)
        digest.add(basis.y)
        digest.add(basis.z)
        digest.add(scale)
    }
}

/// Result of sampling active force fields at a world point.
public struct ForceFieldSample: Codable, Equatable, Sendable {
    public let point: D3
    public let force: D3
    public let acceleration: D3

    public init(point: D3, force: D3, acceleration: D3) {
        self.point = point
        self.force = force
        self.acceleration = acceleration
    }
}

extension Game {
    /// Collect enabled force fields matching the requested targets in deterministic sorted entity ID order.
    func activeForceFields(forRigid: Bool, forDeformable: Bool) -> [EvaluatedForceField] {
        var result: [EvaluatedForceField] = []
        for id in orderedIDs {
            guard entities[id]?.forceField != nil else { continue }
            guard let world = presentedEntity(id) ?? worldEntity(id),
                  let field = world.forceField, field.isEnabled else { continue }
            if forRigid && !field.affectsRigid { continue }
            if forDeformable && !field.affectsDeformable { continue }
            result.append(EvaluatedForceField(id: id, field: field, entity: world))
        }
        return result
    }

    /// Wake sleeping dynamic bodies experiencing a noticeable acceleration from active force fields.
    func wakeBodiesForForceFields(_ fields: [EvaluatedForceField], ids: [String], time: Double) {
        var anyActive = false
        for id in ids {
            guard let entity = entities[id], entity.body?.kind == .dynamic else { continue }
            let mass = Double(entity.body!.mass)
            let force = ForceField.netForce(fields, at: entity.position, velocity: entity.velocity, mass: mass, time: time, dt: Self.timeStep)
            if force.norm > 1e-4 * mass {
                if physicsRest.sleeping(id) { wakeIsland(of: id) }
                anyActive = true
            }
        }
        if anyActive { physicsSleeping = false }
    }

    /// Sample the combined force (N) and acceleration (m/s²) of all active force fields,
    /// or a single named force field entity, at `point`.
    public func sampleForceField(
        at point: D3,
        velocity: D3 = .zero,
        mass: Double = 1.0,
        entity id: String? = nil,
        time: Double? = nil
    ) throws -> ForceFieldSample {
        guard point.inWorld else {
            throw SceneError.invalidEntity(id ?? "forceField", reason: "sample point must be finite and within 1e13 m")
        }
        guard velocity.inWorld else {
            throw SceneError.invalidEntity(id ?? "forceField", reason: "sample velocity must be finite and within 1e13 m/s")
        }
        guard mass.isFinite && mass > 0 && mass <= 1e9 else {
            throw SceneError.invalidEntity(id ?? "forceField", reason: "sample mass must be finite, > 0, and <= 1e9 kg")
        }
        let sampleTime = time ?? (Double(tick) * Self.timeStep)
        guard sampleTime.isFinite else {
            throw SceneError.invalidEntity(id ?? "forceField", reason: "sample time must be finite")
        }
        let fields: [EvaluatedForceField]
        if let id {
            guard let raw = entities[id] else {
                throw SceneError.invalidEntity(id, reason: "does not exist")
            }
            guard let world = presentedEntity(id) ?? worldEntity(id), let field = world.forceField ?? raw.forceField else {
                throw SceneError.invalidEntity(id, reason: "does not have a forceField")
            }
            fields = field.isEnabled ? [EvaluatedForceField(id: id, field: field, entity: world)] : []
        } else {
            fields = activeForceFields(forRigid: false, forDeformable: false)
        }
        let force = ForceField.netForce(fields, at: point, velocity: velocity, mass: mass, time: sampleTime, dt: nil)
        return ForceFieldSample(point: point, force: force, acceleration: force / mass)
    }
}
