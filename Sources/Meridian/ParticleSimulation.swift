import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// Deterministic SplitMix64 pseudorandom generator (pure value type, portable across platforms).
struct ParticleRNG: Equatable, Sendable {
    var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    @inline(__always)
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform float in `[0, 1)`.
    @inline(__always)
    mutating func nextFloat() -> Float {
        Float(next() >> 40) * (1.0 / 16_777_216.0)
    }

    /// Uniform float in `[low, high]`.
    @inline(__always)
    mutating func nextRange(_ low: Float, _ high: Float) -> Float {
        if high <= low { return low }
        return low + (high - low) * nextFloat()
    }
}

/// Area-weighted triangle CDF for deterministic `surfaceMesh` emission.
struct ParticleSurfaceSampler {
    struct Triangle {
        let a, b, c, normal: V3
    }

    let triangles: [Triangle]
    let cdf: [Double]
    let totalArea: Double

    init(meshes: [Mesh], scale: V3) {
        var tris: [Triangle] = []
        var cumulative: [Double] = []
        var areaSum = 0.0
        for mesh in meshes {
            let verts = mesh.vertices
            let indices = mesh.indices
            let triCount = indices.count / 3
            tris.reserveCapacity(tris.count + triCount)
            cumulative.reserveCapacity(cumulative.count + triCount)
            var t = 0
            while t + 2 < indices.count {
                let p0 = verts[Int(indices[t])].position * scale
                let p1 = verts[Int(indices[t + 1])].position * scale
                let p2 = verts[Int(indices[t + 2])].position * scale
                let e1 = p1 - p0
                let e2 = p2 - p0
                let cr = cross(e1, e2)
                let len = length(cr)
                if len > 1e-8 && len.isFinite {
                    let area = 0.5 * Double(len)
                    areaSum += area
                    tris.append(Triangle(a: p0, b: p1, c: p2, normal: cr / len))
                    cumulative.append(areaSum)
                }
                t += 3
            }
        }
        self.triangles = tris
        self.cdf = cumulative
        self.totalArea = areaSum
    }

    var isEmpty: Bool { triangles.isEmpty || totalArea <= 0 }

    func sample(u0: Float, u1: Float, u2: Float) -> (position: V3, normal: V3) {
        let target = Double(u0) * totalArea
        var lo = 0
        var hi = cdf.count - 1
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if cdf[mid] < target {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        let tri = triangles[lo]
        let r1 = sqrtf(max(0, u1))
        let w0: Float = 1 - r1
        let w1: Float = r1 * (1 - u2)
        let w2: Float = r1 * u2
        let p0 = tri.a * w0
        let p1 = tri.b * w1
        let p2 = tri.c * w2
        let pos = p0 + p1 + p2
        return (pos, tri.normal)
    }
}

/// Pre-resolved terrain callback for particle collision.
struct ParticleTerrainSampler {
    let height: (Double, Double) -> Double
    let normal: (Double, Double) -> D3
}

/// Pre-resolved solid collider in world space for deterministic swept particle collision.
struct ParticleCollider {
    let id: String
    let body: RigidBody
    let linear: D3
    let angular: D3
    let minWorld: D3
    let maxWorld: D3
    let surface: TriangleMesh?

    init?(entity: Entity, body: RigidBody, motion: RigidMotion) {
        guard entity.collides, entity.body?.kind != .trigger else { return nil }
        self.id = entity.id
        self.body = body
        self.linear = motion.linear
        self.angular = motion.angular
        self.surface = body.triangleSurface
        let pos = body.position
        let ext: D3
        if body.shape == nil && body.radius <= 0 {
            let hx = body.half.x
            let hy = body.half.y
            let hz = body.half.z
            let bx = body.basis.x
            let by = body.basis.y
            let bz = body.basis.z
            let ex = abs(bx.x) * hx + abs(by.x) * hy + abs(bz.x) * hz
            let ey = abs(bx.y) * hx + abs(by.y) * hy + abs(bz.y) * hz
            let ez = abs(bx.z) * hx + abs(by.z) * hy + abs(bz.z) * hz
            ext = D3(ex, ey, ez)
        } else {
            let r = body.radius > 0 ? body.radius : body.half.norm
            ext = D3(repeating: r)
        }
        self.minWorld = pos - ext
        self.maxWorld = pos + ext
    }

    @inline(__always)
    func velocity(at point: D3) -> D3 {
        if linear == .zero && angular == .zero { return .zero }
        let arm = point - body.position
        return linear + angular.crossed(with: arm)
    }

    func sweep(from start: D3, to end: D3, skin: Double) -> (fraction: Double, point: D3, normal: D3)? {
        if let surface {
            guard let hit = body.meshTouch(surface, from: start, to: end, skin: skin) else { return nil }
            let seg = end - start
            let segLenSq = (seg * seg).sum()
            let frac: Double = segLenSq > 1e-18 ? min(1, max(0, ((hit.0 - start) * seg).sum() / segLenSq)) : 0
            return (frac, hit.0, hit.1)
        }
        let move = end - start
        let moved = move.norm
        let ended = body.surface(at: end)
        if ended.distance > skin + moved { return nil }
        if let touch = body.firstTouch(from: start, to: end, skin: skin) {
            let at = start + move * touch.fraction
            return (touch.fraction, at, touch.normal)
        }
        if ended.distance < skin {
            let pushed = end + ended.normal * (skin - ended.distance)
            return (0, pushed, ended.normal)
        }
        return nil
    }
}

/// Transient, pure-value-type Structure-of-Arrays simulation state for one `ParticleSystem`.
/// Copied on `Game.fork()` and omitted from saved scene JSON.
struct ParticleState: Equatable, Sendable {
    /// World-space precision anchor when `space == .world` (unused / zero in `.local` space).
    var origin: D3
    var px: [Float] = []
    var py: [Float] = []
    var pz: [Float] = []
    var vx: [Float] = []
    var vy: [Float] = []
    var vz: [Float] = []
    var age: [Float] = []
    var lifetime: [Float] = []
    var rotation: [Float] = []
    var rotSpeed: [Float] = []
    var id: [UInt32] = []
    var rng: ParticleRNG
    var emissionAccumulator: Double = 0
    var stepTick: Int = 0
    var totalSpawned: UInt64 = 0
    var totalKilled: UInt64 = 0
    var nextParticleID: UInt32 = 1
    var revision: UInt64 = 0

    var count: Int { age.count }

    init(seed: UInt64, origin: D3, capacity: Int = 0) {
        self.origin = origin
        self.rng = ParticleRNG(seed: seed)
        if capacity > 0 { reserveCapacity(min(capacity, ParticleSystem.maxParticlesRange.upperBound)) }
    }

    mutating func reserveCapacity(_ n: Int) {
        if age.capacity >= n { return }
        px.reserveCapacity(n); py.reserveCapacity(n); pz.reserveCapacity(n)
        vx.reserveCapacity(n); vy.reserveCapacity(n); vz.reserveCapacity(n)
        age.reserveCapacity(n); lifetime.reserveCapacity(n)
        rotation.reserveCapacity(n); rotSpeed.reserveCapacity(n)
        id.reserveCapacity(n)
    }

    private static let twoPi: Float = Float.pi * 2
    private static let collisionSkin: Double = 0.005

    @inline(__always)
    private mutating func randomUnitSphere() -> V3 {
        let z: Float = 1 - 2 * rng.nextFloat()
        let r = sqrtf(max(0, 1 - z * z))
        let phi = Self.twoPi * rng.nextFloat()
        return V3(r * cosf(phi), z, r * sinf(phi))
    }

    mutating func spawn(
        count requested: Int,
        settings: ParticleSystem,
        entityPosition: D3,
        basis: Basis,
        sampler: ParticleSurfaceSampler?
    ) {
        guard requested > 0 else { return }
        let room = settings.maxParticles - age.count
        guard room > 0 else { return }
        let toSpawn = min(requested, room)
        if age.isEmpty && settings.space == .world {
            origin = entityPosition
        }
        let targetCount = age.count + toSpawn
        if age.capacity < targetCount {
            let grown = min(settings.maxParticles, max(targetCount, max(64, age.capacity * 2)))
            reserveCapacity(grown)
        }
        let isWorld = settings.space == .world
        let anchorDelta = isWorld ? (entityPosition - origin) : .zero
        let adx = Float(anchorDelta.x), ady = Float(anchorDelta.y), adz = Float(anchorDelta.z)
        let bx = V3(Float(basis.x.x), Float(basis.x.y), Float(basis.x.z))
        let by = V3(Float(basis.y.x), Float(basis.y.y), Float(basis.y.z))
        let bz = V3(Float(basis.z.x), Float(basis.z.y), Float(basis.z.z))
        let hasSampler = sampler?.isEmpty == false

        for _ in 0..<toSpawn {
            let localPos: V3
            let localDir: V3
            switch settings.shape {
            case .point:
                localPos = .zero
                localDir = randomUnitSphere()
            case .sphere(let radius):
                let dir = randomUnitSphere()
                if radius > 0 {
                    let u = rng.nextFloat()
                    let rad = radius * (u > 0 ? powf(u, 1.0 / 3.0) : 0)
                    localPos = dir * rad
                } else {
                    localPos = .zero
                }
                localDir = dir
            case .box(let extents):
                let lx = (rng.nextFloat() - 0.5) * extents.x
                let ly = (rng.nextFloat() - 0.5) * extents.y
                let lz = (rng.nextFloat() - 0.5) * extents.z
                localPos = V3(lx, ly, lz)
                localDir = V3(0, 1, 0)
            case .cone(let angle, let radius):
                if radius > 0 {
                    let rad = radius * sqrtf(rng.nextFloat())
                    let phi = Self.twoPi * rng.nextFloat()
                    localPos = V3(rad * cosf(phi), 0, rad * sinf(phi))
                } else {
                    localPos = .zero
                }
                if angle <= 1e-6 {
                    localDir = V3(0, 1, 0)
                } else {
                    let cosMax = cosf(angle)
                    let cosTheta = 1 + (cosMax - 1) * rng.nextFloat()
                    let sinTheta = sqrtf(max(0, 1 - cosTheta * cosTheta))
                    let dirPhi = Self.twoPi * rng.nextFloat()
                    localDir = V3(sinTheta * cosf(dirPhi), cosTheta, sinTheta * sinf(dirPhi))
                }
            case .surfaceMesh:
                if hasSampler, let sampler {
                    let s = sampler.sample(u0: rng.nextFloat(), u1: rng.nextFloat(), u2: rng.nextFloat())
                    localPos = s.position
                    localDir = s.normal
                } else {
                    localPos = .zero
                    localDir = randomUnitSphere()
                }
            }

            let speed = rng.nextRange(settings.speedMin, settings.speedMax)
            let life = rng.nextRange(settings.lifetimeMin, settings.lifetimeMax)
            let spin = rng.nextRange(settings.rotationSpeedMin, settings.rotationSpeedMax)

            let spx: Float, spy: Float, spz: Float
            let svx: Float, svy: Float, svz: Float
            if isWorld {
                let rx = bx * localPos.x + by * localPos.y + bz * localPos.z
                let rd = bx * localDir.x + by * localDir.y + bz * localDir.z
                spx = adx + rx.x; spy = ady + rx.y; spz = adz + rx.z
                svx = rd.x * speed; svy = rd.y * speed; svz = rd.z * speed
            } else {
                spx = localPos.x; spy = localPos.y; spz = localPos.z
                svx = localDir.x * speed; svy = localDir.y * speed; svz = localDir.z * speed
            }

            px.append(spx); py.append(spy); pz.append(spz)
            vx.append(svx); vy.append(svy); vz.append(svz)
            age.append(0)
            lifetime.append(life)
            rotation.append(0)
            rotSpeed.append(spin)
            id.append(nextParticleID)
            nextParticleID &+= 1
            if nextParticleID == 0 { nextParticleID = 1 }
        }
        totalSpawned &+= UInt64(toSpawn)
        revision &+= 1
    }

    mutating func step(
        settings: ParticleSystem,
        entityPosition: D3,
        basis: Basis,
        gravity: Double,
        fields: [EvaluatedForceField],
        colliders: [ParticleCollider],
        terrain: ParticleTerrainSampler?,
        sampler: () -> ParticleSurfaceSampler?,
        dt: Float,
        time: Double
    ) {
        let dtD = Double(dt)
        var scheduled = 0
        if settings.enabled {
            emissionAccumulator += Double(settings.rate) * dtD
            let whole = Int(emissionAccumulator)
            if whole > 0 {
                emissionAccumulator -= Double(whole)
                scheduled += whole
            }
            let currentTick = stepTick
            for burst in settings.bursts {
                guard currentTick >= burst.tick else { continue }
                let cycles = burst.cycles ?? 1
                let interval = burst.intervalTicks ?? 1
                let elapsed = currentTick - burst.tick
                if elapsed % interval == 0 && (elapsed / interval) < cycles {
                    scheduled += burst.count
                }
            }
        }

        let alive = age.count
        let hasFields = !fields.isEmpty
        let hasCollision: Bool
        switch settings.collision {
        case .none: hasCollision = false
        case .bounce, .kill: hasCollision = terrain != nil || !colliders.isEmpty
        }

        if alive > 0 {
            let worldGrav = D3(0, -gravity * Double(settings.gravityScale), 0)
            let isWorld = settings.space == .world
            let simGravD = isWorld ? worldGrav : basis.inverse(worldGrav)
            let gx = Float(simGravD.x) * dt
            let gy = Float(simGravD.y) * dt
            let gz = Float(simGravD.z) * dt
            let dragFactor: Float = settings.drag > 0 ? expf(-settings.drag * dt) : 1.0
            let useDrag = settings.drag > 0

            if !hasFields && !hasCollision {
                integrateFast(alive: alive, gx: gx, gy: gy, gz: gz, dragFactor: dragFactor, useDrag: useDrag, dt: dt)
            } else if hasFields && !hasCollision {
                integrateWithFields(
                    alive: alive, isWorld: isWorld, origin: origin, entityPosition: entityPosition, basis: basis,
                    gx: gx, gy: gy, gz: gz, dragFactor: dragFactor, useDrag: useDrag,
                    fields: fields, dt: dt, dtD: dtD, time: time
                )
            } else {
                integrateWithCollision(
                    alive: alive, isWorld: isWorld, entityPosition: entityPosition, basis: basis,
                    gx: gx, gy: gy, gz: gz, dragFactor: dragFactor, useDrag: useDrag,
                    fields: fields, colliders: colliders, terrain: terrain,
                    collision: settings.collision, dt: dt, dtD: dtD, time: time
                )
            }
            revision &+= 1
        }

        if scheduled > 0 {
            let room = settings.maxParticles - age.count
            if room > 0 {
                spawn(
                    count: min(scheduled, room),
                    settings: settings,
                    entityPosition: entityPosition,
                    basis: basis,
                    sampler: sampler()
                )
            }
        }
        stepTick += 1
    }

    private mutating func integrateFast(
        alive: Int, gx: Float, gy: Float, gz: Float,
        dragFactor: Float, useDrag: Bool, dt: Float
    ) {
        var write = 0
        var killed: UInt64 = 0
        for i in 0..<alive {
            let nextAge = age[i] + dt
            if nextAge >= lifetime[i] {
                killed &+= 1
                continue
            }
            var nvx = vx[i] + gx
            var nvy = vy[i] + gy
            var nvz = vz[i] + gz
            if useDrag {
                nvx *= dragFactor
                nvy *= dragFactor
                nvz *= dragFactor
            }
            px[write] = px[i] + nvx * dt
            py[write] = py[i] + nvy * dt
            pz[write] = pz[i] + nvz * dt
            vx[write] = nvx
            vy[write] = nvy
            vz[write] = nvz
            age[write] = nextAge
            lifetime[write] = lifetime[i]
            rotation[write] = rotation[i] + rotSpeed[i] * dt
            rotSpeed[write] = rotSpeed[i]
            id[write] = id[i]
            write += 1
        }
        if write < alive { truncate(to: write) }
        totalKilled &+= killed
    }

    private mutating func integrateWithFields(
        alive: Int, isWorld: Bool, origin: D3, entityPosition: D3, basis: Basis,
        gx: Float, gy: Float, gz: Float, dragFactor: Float, useDrag: Bool,
        fields: [EvaluatedForceField], dt: Float, dtD: Double, time: Double
    ) {
        let block = 2048
        let blocks = (alive + block - 1) / block
        let ox = origin.x, oy = origin.y, oz = origin.z
        #if canImport(Dispatch)
        let parallel = blocks > 1 && alive >= 4096
        #else
        let parallel = false
        #endif
        if parallel {
            #if canImport(Dispatch)
            px.withUnsafeMutableBufferPointer { bpx in
                py.withUnsafeMutableBufferPointer { bpy in
                    pz.withUnsafeMutableBufferPointer { bpz in
                        vx.withUnsafeMutableBufferPointer { bvx in
                            vy.withUnsafeMutableBufferPointer { bvy in
                                vz.withUnsafeMutableBufferPointer { bvz in
                                    age.withUnsafeMutableBufferPointer { bage in
                                        lifetime.withUnsafeBufferPointer { blife in
                                            rotation.withUnsafeMutableBufferPointer { brot in
                                                rotSpeed.withUnsafeBufferPointer { brs in
                                                    nonisolated(unsafe) let ppx = bpx.baseAddress!
                                                    nonisolated(unsafe) let ppy = bpy.baseAddress!
                                                    nonisolated(unsafe) let ppz = bpz.baseAddress!
                                                    nonisolated(unsafe) let pvx = bvx.baseAddress!
                                                    nonisolated(unsafe) let pvy = bvy.baseAddress!
                                                    nonisolated(unsafe) let pvz = bvz.baseAddress!
                                                    nonisolated(unsafe) let page = bage.baseAddress!
                                                    nonisolated(unsafe) let plife = blife.baseAddress!
                                                    nonisolated(unsafe) let prot = brot.baseAddress!
                                                    nonisolated(unsafe) let prs = brs.baseAddress!
                                                    let run: @Sendable (Int) -> Void = { b in
                                                        let start = b * block
                                                        let end = min(alive, start + block)
                                                        for i in start..<end {
                                                            let nextAge = page[i] + dt
                                                            page[i] = nextAge
                                                            if nextAge >= plife[i] { continue }
                                                            let lx = Double(ppx[i]), ly = Double(ppy[i]), lz = Double(ppz[i])
                                                            let lvx = Double(pvx[i]), lvy = Double(pvy[i]), lvz = Double(pvz[i])
                                                            let wPos: D3
                                                            let wVel: D3
                                                            if isWorld {
                                                                wPos = D3(ox + lx, oy + ly, oz + lz)
                                                                wVel = D3(lvx, lvy, lvz)
                                                            } else {
                                                                wPos = entityPosition + basis.rotate(D3(lx, ly, lz))
                                                                wVel = basis.rotate(D3(lvx, lvy, lvz))
                                                            }
                                                            let force = ForceField.netForce(fields, at: wPos, velocity: wVel, mass: 1.0, time: time, dt: dtD)
                                                            let simF = isWorld ? force : basis.inverse(force)
                                                            var nvx = pvx[i] + Float(simF.x) * dt + gx
                                                            var nvy = pvy[i] + Float(simF.y) * dt + gy
                                                            var nvz = pvz[i] + Float(simF.z) * dt + gz
                                                            if useDrag {
                                                                nvx *= dragFactor; nvy *= dragFactor; nvz *= dragFactor
                                                            }
                                                            ppx[i] += nvx * dt; ppy[i] += nvy * dt; ppz[i] += nvz * dt
                                                            pvx[i] = nvx; pvy[i] = nvy; pvz[i] = nvz
                                                            prot[i] += prs[i] * dt
                                                        }
                                                    }
                                                    DispatchQueue.concurrentPerform(iterations: blocks, execute: run)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            compactExpired(alive: alive)
            return
            #endif
        }
        var write = 0
        var killed: UInt64 = 0
        for i in 0..<alive {
            let nextAge = age[i] + dt
            if nextAge >= lifetime[i] { killed &+= 1; continue }
            let lx = Double(px[i]), ly = Double(py[i]), lz = Double(pz[i])
            let lvx = Double(vx[i]), lvy = Double(vy[i]), lvz = Double(vz[i])
            let wPos = isWorld ? D3(ox + lx, oy + ly, oz + lz) : (entityPosition + basis.rotate(D3(lx, ly, lz)))
            let wVel = isWorld ? D3(lvx, lvy, lvz) : basis.rotate(D3(lvx, lvy, lvz))
            let force = ForceField.netForce(fields, at: wPos, velocity: wVel, mass: 1.0, time: time, dt: dtD)
            let simF = isWorld ? force : basis.inverse(force)
            var nvx = vx[i] + Float(simF.x) * dt + gx
            var nvy = vy[i] + Float(simF.y) * dt + gy
            var nvz = vz[i] + Float(simF.z) * dt + gz
            if useDrag {
                nvx *= dragFactor; nvy *= dragFactor; nvz *= dragFactor
            }
            px[write] = px[i] + nvx * dt
            py[write] = py[i] + nvy * dt
            pz[write] = pz[i] + nvz * dt
            vx[write] = nvx; vy[write] = nvy; vz[write] = nvz
            age[write] = nextAge
            lifetime[write] = lifetime[i]
            rotation[write] = rotation[i] + rotSpeed[i] * dt
            rotSpeed[write] = rotSpeed[i]
            id[write] = id[i]
            write += 1
        }
        if write < alive { truncate(to: write) }
        totalKilled &+= killed
    }

    private mutating func integrateWithCollision(
        alive: Int, isWorld: Bool, entityPosition: D3, basis: Basis,
        gx: Float, gy: Float, gz: Float, dragFactor: Float, useDrag: Bool,
        fields: [EvaluatedForceField], colliders: [ParticleCollider], terrain: ParticleTerrainSampler?,
        collision: ParticleCollision, dt: Float, dtD: Double, time: Double
    ) {
        let hasFields = !fields.isEmpty
        let skin = Self.collisionSkin
        let skinVec = D3(repeating: skin + 1e-4)
        var write = 0
        var killed: UInt64 = 0

        for i in 0..<alive {
            let nextAge = age[i] + dt
            if nextAge >= lifetime[i] { killed &+= 1; continue }
            let startL = D3(Double(px[i]), Double(py[i]), Double(pz[i]))
            let startW = isWorld ? (origin + startL) : (entityPosition + basis.rotate(startL))

            var nvx = vx[i] + gx
            var nvy = vy[i] + gy
            var nvz = vz[i] + gz
            if hasFields {
                let velL = D3(Double(vx[i]), Double(vy[i]), Double(vz[i]))
                let velW = isWorld ? velL : basis.rotate(velL)
                let force = ForceField.netForce(fields, at: startW, velocity: velW, mass: 1.0, time: time, dt: dtD)
                let simF = isWorld ? force : basis.inverse(force)
                nvx += Float(simF.x) * dt
                nvy += Float(simF.y) * dt
                nvz += Float(simF.z) * dt
            }
            if useDrag {
                nvx *= dragFactor; nvy *= dragFactor; nvz *= dragFactor
            }
            var endL = D3(startL.x + Double(nvx) * dtD, startL.y + Double(nvy) * dtD, startL.z + Double(nvz) * dtD)
            let endW = isWorld ? (origin + endL) : (entityPosition + basis.rotate(endL))

            let segMin = pointwiseMin(startW, endW) - skinVec
            let segMax = pointwiseMax(startW, endW) + skinVec
            var bestFrac = 2.0
            var bestPoint = endW
            var bestNormal = D3(0, 1, 0)
            var bestVel = D3.zero
            var didHit = false

            if let terrain {
                let hEnd = terrain.height(endW.x, endW.z)
                if endW.y <= hEnd + skin {
                    let hStart = terrain.height(startW.x, startW.z)
                    let dStart = startW.y - (hStart + skin)
                    let dEnd = endW.y - (hEnd + skin)
                    let denom = dStart - dEnd
                    let frac: Double = denom > 1e-12 ? min(1, max(0, dStart / denom)) : 0
                    let hx = startW.x + (endW.x - startW.x) * frac
                    let hz = startW.z + (endW.z - startW.z) * frac
                    let hy = terrain.height(hx, hz) + skin
                    let n = terrain.normal(hx, hz)
                    bestFrac = frac
                    bestPoint = D3(hx, hy, hz)
                    bestNormal = n.norm > 1e-9 ? (n / n.norm) : D3(0, 1, 0)
                    bestVel = .zero
                    didHit = true
                }
            }

            for c in colliders {
                if segMax.x < c.minWorld.x || segMin.x > c.maxWorld.x ||
                   segMax.y < c.minWorld.y || segMin.y > c.maxWorld.y ||
                   segMax.z < c.minWorld.z || segMin.z > c.maxWorld.z {
                    continue
                }
                if let hit = c.sweep(from: startW, to: endW, skin: skin), hit.fraction < bestFrac {
                    bestFrac = hit.fraction
                    bestPoint = hit.point + hit.normal * skin
                    bestNormal = hit.normal
                    bestVel = c.velocity(at: hit.point)
                    didHit = true
                }
            }

            if didHit {
                switch collision {
                case .none:
                    break
                case .kill:
                    killed &+= 1
                    continue
                case .bounce(let restitution, let friction):
                    let vL = D3(Double(nvx), Double(nvy), Double(nvz))
                    var vW = isWorld ? vL : basis.rotate(vL)
                    let vRel = vW - bestVel
                    let vn = (vRel * bestNormal).sum()
                    if vn < 0 {
                        let vNorm = bestNormal * vn
                        let vTan = vRel - vNorm
                        let keepTan = max(0.0, 1.0 - Double(friction))
                        let bounceN = bestNormal * (-vn * Double(restitution))
                        vW = bestVel + vTan * keepTan + bounceN
                    }
                    let vOut = isWorld ? vW : basis.inverse(vW)
                    nvx = Float(vOut.x); nvy = Float(vOut.y); nvz = Float(vOut.z)
                    endL = isWorld ? (bestPoint - origin) : basis.inverse(bestPoint - entityPosition)
                }
            }

            px[write] = Float(endL.x); py[write] = Float(endL.y); pz[write] = Float(endL.z)
            vx[write] = nvx; vy[write] = nvy; vz[write] = nvz
            age[write] = nextAge
            lifetime[write] = lifetime[i]
            rotation[write] = rotation[i] + rotSpeed[i] * dt
            rotSpeed[write] = rotSpeed[i]
            id[write] = id[i]
            write += 1
        }
        if write < alive { truncate(to: write) }
        totalKilled &+= killed
    }

    private mutating func compactExpired(alive: Int) {
        var write = 0
        var killed: UInt64 = 0
        for i in 0..<alive {
            if age[i] >= lifetime[i] { killed &+= 1; continue }
            if write != i {
                px[write] = px[i]; py[write] = py[i]; pz[write] = pz[i]
                vx[write] = vx[i]; vy[write] = vy[i]; vz[write] = vz[i]
                age[write] = age[i]; lifetime[write] = lifetime[i]
                rotation[write] = rotation[i]; rotSpeed[write] = rotSpeed[i]
                id[write] = id[i]
            }
            write += 1
        }
        if write < alive { truncate(to: write) }
        totalKilled &+= killed
    }

    private mutating func truncate(to newCount: Int) {
        let drop = age.count - newCount
        guard drop > 0 else { return }
        px.removeLast(drop); py.removeLast(drop); pz.removeLast(drop)
        vx.removeLast(drop); vy.removeLast(drop); vz.removeLast(drop)
        age.removeLast(drop); lifetime.removeLast(drop)
        rotation.removeLast(drop); rotSpeed.removeLast(drop)
        id.removeLast(drop)
    }

    func report(name: String, settings: ParticleSystem, entityPosition: D3, basis: Basis) -> ParticleReport {
        let n = age.count
        let modeLabel = settings.renderMode.kind.rawValue
        guard n > 0 else {
            return ParticleReport(
                name: name, enabled: settings.enabled, aliveCount: 0, maxParticles: settings.maxParticles,
                totalSpawned: totalSpawned, totalKilled: totalKilled, stepTick: stepTick, seed: settings.seed,
                boundsMin: nil, boundsMax: nil, centroid: nil, maxSpeed: 0, meanAge: 0,
                renderMode: modeLabel, blend: settings.blend, space: settings.space
            )
        }
        let isWorld = settings.space == .world
        var minX = Double.infinity, minY = Double.infinity, minZ = Double.infinity
        var maxX = -Double.infinity, maxY = -Double.infinity, maxZ = -Double.infinity
        var sumX = 0.0, sumY = 0.0, sumZ = 0.0
        var maxSpeedSq: Float = 0
        var ageSum = 0.0
        for i in 0..<n {
            let local = D3(Double(px[i]), Double(py[i]), Double(pz[i]))
            let w = isWorld ? (origin + local) : (entityPosition + basis.rotate(local))
            if w.x < minX { minX = w.x }; if w.y < minY { minY = w.y }; if w.z < minZ { minZ = w.z }
            if w.x > maxX { maxX = w.x }; if w.y > maxY { maxY = w.y }; if w.z > maxZ { maxZ = w.z }
            sumX += w.x; sumY += w.y; sumZ += w.z
            let spSq = vx[i] * vx[i] + vy[i] * vy[i] + vz[i] * vz[i]
            if spSq > maxSpeedSq { maxSpeedSq = spSq }
            ageSum += Double(age[i])
        }
        let invN = 1.0 / Double(n)
        return ParticleReport(
            name: name, enabled: settings.enabled, aliveCount: n, maxParticles: settings.maxParticles,
            totalSpawned: totalSpawned, totalKilled: totalKilled, stepTick: stepTick, seed: settings.seed,
            boundsMin: D3(minX, minY, minZ), boundsMax: D3(maxX, maxY, maxZ),
            centroid: D3(sumX * invN, sumY * invN, sumZ * invN),
            maxSpeed: maxSpeedSq.squareRoot(), meanAge: Float(ageSum * invN),
            renderMode: modeLabel, blend: settings.blend, space: settings.space
        )
    }
}

extension Basis: @unchecked Sendable {}

extension Game {
    var orderedParticleSystems: [String] {
        if let particleIDs { return particleIDs }
        let ids = orderedIDs.filter { entities[$0]?.particles != nil }
        particleIDs = ids
        return ids
    }

    func refreshParticles(_ entity: Entity, replacing old: Entity?) {
        let prev = old?.particles
        let next = entity.particles
        if prev == nil && next == nil { return }
        if prev == nil && next != nil { particleSystemCount += 1; particleIDs = nil }
        if prev != nil && next == nil {
            particleSystemCount -= 1
            particleIDs = nil
            particleStates[entity.id] = nil
            return
        }
        guard let next else { return }
        if let prev,
           prev.seed == next.seed,
           prev.space == next.space,
           prev.maxParticles == next.maxParticles,
           prev.prewarmTicks == next.prewarmTicks,
           particleStates[entity.id] != nil {
            // Preserve live particles when only rate, ramps, or tuning parameters changed.
            return
        }
        particleStates[entity.id] = nil
        if next.enabled && next.prewarmTicks > 0 {
            prewarmParticleSystem(entity.id)
        }
    }

    /// Attach or replace a `ParticleSystem` on an existing entity. Fails atomically on invalid fields or missing assets.
    public func setParticleSystem(_ system: ParticleSystem, for id: String) throws {
        guard var entity = entities[id] else {
            throw SceneError.invalidEntity(id, reason: "does not exist")
        }
        entity.particles = system
        try upsert(entity)
    }

    /// Remove the `ParticleSystem` component and drop live particles for an existing entity.
    public func clearParticleSystem(for id: String) throws {
        guard var entity = entities[id] else {
            throw SceneError.invalidEntity(id, reason: "does not exist")
        }
        entity.particles = nil
        try upsert(entity)
    }

    /// Clear transient particle state for one entity and re-run `prewarmTicks` when enabled.
    public func resetParticleSystem(_ id: String) {
        particleStates[id] = nil
        if let settings = entities[id]?.particles, settings.enabled && settings.prewarmTicks > 0 {
            prewarmParticleSystem(id)
        }
    }

    /// Clear transient particle state for all entities and re-run `prewarmTicks`.
    public func resetAllParticleSystems() {
        particleStates.removeAll(keepingCapacity: true)
        prewarmParticleSystems()
    }

    /// Immediately spawn `count` (`1...65536`) particles on an entity with a `ParticleSystem`, clamped to `maxParticles`.
    public func burstParticles(for id: String, count: Int) throws {
        guard let raw = entities[id] else {
            throw SceneError.invalidEntity(id, reason: "does not exist")
        }
        guard let world = presentedEntity(id) ?? worldEntity(id),
              let settings = world.particles ?? raw.particles else {
            throw SceneError.invalidEntity(id, reason: "does not have a particle system")
        }
        guard ParticleSystem.maxParticlesRange.contains(count) else {
            throw SceneError.invalidEntity(id, reason: "burst count is \(count); expected 1...65536")
        }
        var state = particleStates[id] ?? ParticleState(seed: settings.seed, origin: world.position)
        particleStates[id] = nil
        let sampler = settings.shape == .surfaceMesh ? buildSurfaceSampler(for: world) : nil
        state.spawn(count: count, settings: settings, entityPosition: world.position, basis: Basis(world), sampler: sampler)
        particleStates[id] = state
    }

    /// Return diagnostic statistics for a single entity's `ParticleSystem`.
    public func particleReport(for id: String) throws -> ParticleReport {
        guard let raw = entities[id] else {
            throw SceneError.invalidEntity(id, reason: "does not exist")
        }
        guard let world = presentedEntity(id) ?? worldEntity(id),
              let settings = world.particles ?? raw.particles else {
            throw SceneError.invalidEntity(id, reason: "does not have a particle system")
        }
        let state = particleStates[id] ?? ParticleState(seed: settings.seed, origin: world.position)
        return state.report(name: id, settings: settings, entityPosition: world.position, basis: Basis(world))
    }

    /// Return diagnostic statistics for every entity with a `ParticleSystem`, sorted by entity ID.
    public func particleReports() -> [ParticleReport] {
        guard particleSystemCount > 0 else { return [] }
        var list: [ParticleReport] = []
        list.reserveCapacity(particleSystemCount)
        for id in orderedParticleSystems {
            guard let world = presentedEntity(id) ?? worldEntity(id),
                  let settings = world.particles else { continue }
            let state = particleStates[id] ?? ParticleState(seed: settings.seed, origin: world.position)
            list.append(state.report(name: id, settings: settings, entityPosition: world.position, basis: Basis(world)))
        }
        return list
    }

    func prewarmParticleSystems() {
        guard particleSystemCount > 0 else { return }
        for id in orderedParticleSystems {
            prewarmParticleSystem(id)
        }
    }

    private func prewarmParticleSystem(_ id: String) {
        guard let world = presentedEntity(id) ?? worldEntity(id),
              let settings = world.particles,
              settings.enabled, settings.prewarmTicks > 0 else { return }
        let fields = forceFieldCount > 0 ? activeForceFields(forRigid: false, forDeformable: false) : []
        let ground = makeParticleTerrainSampler()
        let needsCollision = settings.collision != .none
        let allColliders = needsCollision ? collectParticleColliders() : []
        let filteredColliders = needsCollision ? allColliders.filter { $0.id != id } : []
        let sampler = settings.shape == .surfaceMesh ? buildSurfaceSampler(for: world) : nil
        let basis = Basis(world)
        let dt = Float(Self.timeStep)
        let baseTick = tick
        var state = ParticleState(seed: settings.seed, origin: world.position)
        particleStates[id] = nil
        for k in 0..<settings.prewarmTicks {
            let simTime = Double(baseTick - settings.prewarmTicks + k) * Self.timeStep
            state.step(
                settings: settings,
                entityPosition: world.position,
                basis: basis,
                gravity: physics.gravity,
                fields: fields,
                colliders: filteredColliders,
                terrain: ground,
                sampler: { sampler },
                dt: dt,
                time: simTime
            )
        }
        particleStates[id] = state
    }

    func advanceParticleSystems() {
        guard particleSystemCount > 0 else { return }
        let ids = orderedParticleSystems
        guard !ids.isEmpty else { return }
        let fields = forceFieldCount > 0 ? activeForceFields(forRigid: false, forDeformable: false) : []
        let dt = Float(Self.timeStep)
        let now = Double(max(0, tick - 1)) * Self.timeStep
        var terrainSampler: ParticleTerrainSampler?
        var terrainBuilt = false
        var allColliders: [ParticleCollider]?

        for id in ids {
            guard let world = presentedEntity(id) ?? worldEntity(id),
                  let settings = world.particles else { continue }
            let existing = particleStates[id]
            if !settings.enabled && (existing == nil || existing!.count == 0) { continue }
            if !settings.enabled && existing!.count > 0 {
                // Disabled systems keep stepping nothing (or stop emitting while letting existing live?
                // Skip emitting and simulate remaining decay so disabling fades out cleanly).
            }
            let needsCollision = settings.collision != .none
            let ground: ParticleTerrainSampler?
            let collidersForEntity: [ParticleCollider]
            if needsCollision {
                if !terrainBuilt {
                    terrainSampler = makeParticleTerrainSampler()
                    terrainBuilt = true
                }
                ground = terrainSampler
                if allColliders == nil { allColliders = collectParticleColliders() }
                if let list = allColliders, !list.isEmpty {
                    collidersForEntity = list.filter { $0.id != id }
                } else {
                    collidersForEntity = []
                }
            } else {
                ground = nil
                collidersForEntity = []
            }
            var cachedSampler: ParticleSurfaceSampler?
            var builtSampler = false
            let getSampler: () -> ParticleSurfaceSampler? = {
                guard settings.shape == .surfaceMesh else { return nil }
                if !builtSampler {
                    cachedSampler = self.buildSurfaceSampler(for: world)
                    builtSampler = true
                }
                return cachedSampler
            }
            var state = existing ?? ParticleState(seed: settings.seed, origin: world.position)
            particleStates[id] = nil
            state.step(
                settings: settings,
                entityPosition: world.position,
                basis: Basis(world),
                gravity: physics.gravity,
                fields: fields,
                colliders: collidersForEntity,
                terrain: ground,
                sampler: getSampler,
                dt: dt,
                time: now
            )
            particleStates[id] = state
        }
    }

    private func makeParticleTerrainSampler() -> ParticleTerrainSampler? {
        guard let terrain else { return nil }
        return ParticleTerrainSampler(
            height: { x, z in terrain.height(x: x, z: z) },
            normal: { x, z in D3(terrain.normal(x: x, z: z)) }
        )
    }

    private func collectParticleColliders() -> [ParticleCollider] {
        guard !colliders.isEmpty else { return [] }
        var result: [ParticleCollider] = []
        result.reserveCapacity(colliders.count)
        for key in colliders {
            guard let raw = entities[key], raw.collides, raw.body?.kind != .trigger,
                  let world = presentedEntity(key) ?? worldEntity(key) else { continue }
            let body = rigidBody(world)
            var motion = Physics.inheritedMotion(world, in: entities)
            motion.linear += motion.angular.crossed(with: body.position - world.position)
            if let entry = ParticleCollider(entity: world, body: body, motion: motion) {
                result.append(entry)
            }
        }
        return result
    }

    private func buildSurfaceSampler(for entity: Entity) -> ParticleSurfaceSampler? {
        var list: [Mesh] = []
        if let model = assets.models[entity.mesh] {
            for part in model.parts { list.append(part.mesh) }
        } else if let m = shapeMesh(for: entity.mesh, forRender: false) ?? assets.meshes[entity.mesh] {
            list.append(m)
        }
        guard !list.isEmpty else { return nil }
        return ParticleSurfaceSampler(meshes: list, scale: entity.visualScale)
    }

    func resolveParticleMesh(named key: String) -> Mesh? {
        if let m = shapeMesh(for: key, forRender: false) ?? assets.meshes[key] { return m }
        if let model = assets.models[key], let first = model.parts.first { return first.mesh }
        return nil
    }

    /// Return local-space mesh bounds (scaled by `visualScale`) for an entity's emitter guide, if available.
    public func particleEmitterBounds(for id: String) -> (low: V3, high: V3)? {
        guard let entity = entities[id] else { return nil }
        let s = entity.visualScale
        if let model = assets.models[entity.mesh], !model.parts.isEmpty {
            var low = V3(repeating: .infinity), high = V3(repeating: -.infinity)
            for part in model.parts {
                low = pointwiseMin(low, part.mesh.bounds.low * s)
                high = pointwiseMax(high, part.mesh.bounds.high * s)
            }
            return low.x.isFinite ? (low, high) : nil
        }
        guard let mesh = shapeMesh(for: entity.mesh, forRender: false) ?? assets.meshes[entity.mesh] else { return nil }
        return (mesh.bounds.low * s, mesh.bounds.high * s)
    }
}
