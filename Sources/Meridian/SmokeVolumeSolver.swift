import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// Pre-resolved solid obstacle in world space for deterministic smoke voxelization.
struct SmokeObstacle: Sendable {
    enum Shape: Sendable {
        case box
        case sphere
        case cylinder
        case capsule
    }

    let position: D3
    let basisX, basisY, basisZ: D3
    let scale: D3
    let shape: Shape
    let minWorld: D3
    let maxWorld: D3

    init?(entity: Entity) {
        guard entity.collides, entity.body?.kind != .trigger else { return nil }
        let s = D3(entity.scale)
        guard s.x > 1e-6 && s.y > 1e-6 && s.z > 1e-6 else { return nil }
        let basis = Basis(entity)
        self.position = entity.position
        self.basisX = basis.x
        self.basisY = basis.y
        self.basisZ = basis.z
        self.scale = s
        switch entity.body?.shape {
        case .sphere: self.shape = .sphere
        case .cylinder: self.shape = .cylinder
        case .capsule: self.shape = .capsule
        default: self.shape = .box
        }
        let hx = s.x * 0.5
        let hy = s.y * 0.5
        let hz = s.z * 0.5
        let ex = abs(basis.x.x) * hx + abs(basis.y.x) * hy + abs(basis.z.x) * hz
        let ey = abs(basis.x.y) * hx + abs(basis.y.y) * hy + abs(basis.z.y) * hz
        let ez = abs(basis.x.z) * hx + abs(basis.y.z) * hy + abs(basis.z.z) * hz
        let ext = D3(ex, ey, ez)
        self.minWorld = entity.position - ext
        self.maxWorld = entity.position + ext
    }

    @inline(__always)
    func contains(_ world: D3) -> Bool {
        if world.x < minWorld.x || world.x > maxWorld.x ||
           world.y < minWorld.y || world.y > maxWorld.y ||
           world.z < minWorld.z || world.z > maxWorld.z {
            return false
        }
        let d = world - position
        let lx = d.x * basisX.x + d.y * basisX.y + d.z * basisX.z
        let ly = d.x * basisY.x + d.y * basisY.y + d.z * basisY.z
        let lz = d.x * basisZ.x + d.y * basisZ.y + d.z * basisZ.z
        let hx = scale.x * 0.5
        let hy = scale.y * 0.5
        let hz = scale.z * 0.5
        switch shape {
        case .box:
            return abs(lx) <= hx && abs(ly) <= hy && abs(lz) <= hz
        case .sphere:
            let r = min(hx, min(hy, hz))
            return lx * lx + ly * ly + lz * lz <= r * r
        case .cylinder:
            let r = min(hx, hz)
            return abs(ly) <= hy && lx * lx + lz * lz <= r * r
        case .capsule:
            let r = min(hx, min(hy, hz))
            let hh = max(0.0, hy - r)
            let cy = min(hh, max(-hh, ly))
            let dy = ly - cy
            return lx * lx + dy * dy + lz * lz <= r * r
        }
    }
}

/// Pre-resolved `SmokeEmitter` in domain-local space for fast Z-slice injection.
struct EvaluatedSmokeEmitter: Sendable {
    let emitter: SmokeEmitter
    let seed: UInt32
    let position: D3
    let basisX, basisY, basisZ: D3
    let invHalfScale: D3
    let localVelocity: V3
    let minWorld: D3
    let maxWorld: D3

    init?(id: String, emitter: SmokeEmitter, entity: Entity, domainBasis: Basis) {
        guard emitter.isEnabled else { return nil }
        let s = D3(entity.scale)
        guard s.x > 1e-6 && s.y > 1e-6 && s.z > 1e-6 else { return nil }
        let basis = Basis(entity)
        self.emitter = emitter
        var h: UInt32 = 2166136261
        for b in id.utf8 {
            h = (h ^ UInt32(b)) &* 16777619
        }
        self.seed = h
        self.position = entity.position
        self.basisX = basis.x
        self.basisY = basis.y
        self.basisZ = basis.z
        self.invHalfScale = D3(2.0 / s.x, 2.0 / s.y, 2.0 / s.z)
        let worldVel = basis.rotate(D3(emitter.velocity))
        let domVel = domainBasis.inverse(worldVel)
        self.localVelocity = V3(Float(domVel.x), Float(domVel.y), Float(domVel.z))
        let hx = s.x * 0.5
        let hy = s.y * 0.5
        let hz = s.z * 0.5
        let ex = abs(basis.x.x) * hx + abs(basis.y.x) * hy + abs(basis.z.x) * hz
        let ey = abs(basis.x.y) * hx + abs(basis.y.y) * hy + abs(basis.z.y) * hz
        let ez = abs(basis.x.z) * hx + abs(basis.y.z) * hy + abs(basis.z.z) * hz
        let ext = D3(ex, ey, ez)
        self.minWorld = entity.position - ext
        self.maxWorld = entity.position + ext
    }

    /// Returns smooth falloff weight in `[0, 1]` at `world`, or `0` outside the emitter shape.
    @inline(__always)
    func weight(at world: D3, time: Float) -> Float {
        if world.x < minWorld.x || world.x > maxWorld.x ||
           world.y < minWorld.y || world.y > maxWorld.y ||
           world.z < minWorld.z || world.z > maxWorld.z {
            return 0
        }
        let d = world - position
        let nx = Float((d.x * basisX.x + d.y * basisX.y + d.z * basisX.z) * invHalfScale.x)
        let ny = Float((d.x * basisY.x + d.y * basisY.y + d.z * basisY.z) * invHalfScale.y)
        let nz = Float((d.x * basisZ.x + d.y * basisZ.y + d.z * basisZ.z) * invHalfScale.z)
        var w: Float = 0
        switch emitter.shape {
        case .sphere:
            let r2 = nx * nx + ny * ny + nz * nz
            if r2 >= 1 { return 0 }
            let t = 1 - r2
            w = t * t
        case .box:
            let ax = abs(nx), ay = abs(ny), az = abs(nz)
            if ax >= 1 || ay >= 1 || az >= 1 { return 0 }
            let fx = min(1, (1 - ax) * 5)
            let fy = min(1, (1 - ay) * 5)
            let fz = min(1, (1 - az) * 5)
            w = fx * fy * fz
        case .cylinder:
            let ay = abs(ny)
            let r2 = nx * nx + nz * nz
            if ay >= 1 || r2 >= 1 { return 0 }
            let fr = (1 - r2) * (1 - r2)
            let fy = min(1, (1 - ay) * 5)
            w = fr * fy
        }
        let noiseAmt = emitter.resolvedNoise
        if noiseAmt > 0 {
            let px = Float(world.x) * 3.2
            let py = Float(world.y) * 3.2 - time * 2.2
            let pz = Float(world.z) * 3.2
            let n1 = SmokeNoise.value3D(px, py, pz, seed: seed)
            let n2 = SmokeNoise.value3D(px * 2.1 + 11.3, py * 2.1 - time * 1.4, pz * 2.1 + 5.7, seed: seed &+ 7)
            let n = n1 * 0.65 + n2 * 0.35
            let mod = (1 - noiseAmt) + noiseAmt * (0.15 + 1.7 * n)
            w *= max(0, min(1.5, mod))
        }
        return w
    }
}

/// Deterministic integer-hash 3D value noise and fBM shared between the solver and CPU renderer.
enum SmokeNoise {
    @inline(__always)
    static func hash(_ x: Int32, _ y: Int32, _ z: Int32, seed: UInt32) -> Float {
        var h = UInt32(bitPattern: x) &* 0x27d4eb2d
        h ^= UInt32(bitPattern: y) &* 0x165667b1
        h ^= UInt32(bitPattern: z) &* 0x9e3779b9
        h ^= seed &* 0x85ebca6b
        h = (h ^ (h >> 15)) &* 0x2c1b3c6d
        h = (h ^ (h >> 12)) &* 0x297a2d39
        h ^= h >> 15
        return Float(h & 0x00FFFFFF) * (1.0 / 16777215.0)
    }

    @inline(__always)
    static func value3D(_ x: Float, _ y: Float, _ z: Float, seed: UInt32 = 1) -> Float {
        let fx = floorf(x), fy = floorf(y), fz = floorf(z)
        let ix = Int32(fx), iy = Int32(fy), iz = Int32(fz)
        let tx = x - fx, ty = y - fy, tz = z - fz
        let ux = tx * tx * (3 - 2 * tx)
        let uy = ty * ty * (3 - 2 * ty)
        let uz = tz * tz * (3 - 2 * tz)

        let c000 = hash(ix, iy, iz, seed: seed)
        let c100 = hash(ix &+ 1, iy, iz, seed: seed)
        let c010 = hash(ix, iy &+ 1, iz, seed: seed)
        let c110 = hash(ix &+ 1, iy &+ 1, iz, seed: seed)
        let c001 = hash(ix, iy, iz &+ 1, seed: seed)
        let c101 = hash(ix &+ 1, iy, iz &+ 1, seed: seed)
        let c011 = hash(ix, iy &+ 1, iz &+ 1, seed: seed)
        let c111 = hash(ix &+ 1, iy &+ 1, iz &+ 1, seed: seed)

        let x00 = c000 + (c100 - c000) * ux
        let x10 = c010 + (c110 - c010) * ux
        let x01 = c001 + (c101 - c001) * ux
        let x11 = c011 + (c111 - c011) * ux
        let y0 = x00 + (x10 - x00) * uy
        let y1 = x01 + (x11 - x01) * uy
        return y0 + (y1 - y0) * uz
    }

    @inline(__always)
    static func fbm3D(_ x: Float, _ y: Float, _ z: Float) -> Float {
        let a = value3D(x, y, z, seed: 17)
        let b = value3D(x * 2.03 + 13.7, y * 2.03 + 29.1, z * 2.03 + 7.3, seed: 53)
        let c = value3D(x * 4.07 + 41.2, y * 4.07 + 5.9, z * 4.07 + 63.8, seed: 97)
        return a * 0.58 + b * 0.28 + c * 0.14
    }
}

/// Optional terrain height column closure for voxelizing terrain into a smoke domain.
struct SmokeTerrainSampler: @unchecked Sendable {
    let heightAt: @Sendable (Double, Double) -> Double
}

/// Deterministic MAC-staggered 3D Eulerian smoke and fire simulation state.
struct SmokeGridState: Sendable {
    let nx, ny, nz: Int
    var u: [Float]          // (nx + 1) * ny * nz
    var v: [Float]          // nx * (ny + 1) * nz
    var w: [Float]          // nx * ny * (nz + 1)
    var density: [Float]    // nx * ny * nz
    var temperature: [Float]
    var fuel: [Float]
    var solid: [UInt8]

    // Only the live solver needs these. Playback, sampling and checkpoint decoding
    // keep the carried fields above and allocate scratch on the next simulation step.
    private var pressure: [Float] = []
    private var divergence: [Float] = []
    private var uTmp: [Float] = []
    private var vTmp: [Float] = []
    private var wTmp: [Float] = []
    private var sTmp: [Float] = []
    private(set) var scalarBricks: SmokeBricks?
    private(set) var transportReport: SmokeBrickReport?

    var stepTick: Int = 0
    var revision: UInt64 = 0
    var preProjectionRMSDivergence: Float = 0
    var postProjectionRMSDivergence: Float = 0
    var hasActiveContent: Bool = false
    private var cachedPacked: RenderVolumeStorage?

    private static let maxSpeed: Float = 60.0
    private static let sliceBlock = 4

    init(nx: Int, ny: Int, nz: Int) {
        self.nx = nx; self.ny = ny; self.nz = nz
        let cells = nx * ny * nz
        let uCount = (nx + 1) * ny * nz
        let vCount = nx * (ny + 1) * nz
        let wCount = nx * ny * (nz + 1)
        u = [Float](repeating: 0, count: uCount)
        v = [Float](repeating: 0, count: vCount)
        w = [Float](repeating: 0, count: wCount)
        density = [Float](repeating: 0, count: cells)
        temperature = [Float](repeating: 0, count: cells)
        fuel = [Float](repeating: 0, count: cells)
        solid = [UInt8](repeating: 0, count: cells)
    }

    /// Lossy bakes retain the last exact key frame while the live solver advances.
    /// Scratch and render textures are overwritten before their next use.
    func checkpointState() -> Self {
        var copy = self
        copy.pressure = []
        copy.divergence = []
        copy.uTmp = []
        copy.vTmp = []
        copy.wTmp = []
        copy.sTmp = []
        copy.scalarBricks = nil
        copy.transportReport = nil
        copy.cachedPacked = nil
        return copy
    }

    private mutating func prepareScratch() {
        guard pressure.isEmpty else { return }
        pressure = [Float](repeating: 0, count: cellCount)
        divergence = [Float](repeating: 0, count: cellCount)
        uTmp = [Float](repeating: 0, count: u.count)
        vTmp = [Float](repeating: 0, count: v.count)
        wTmp = [Float](repeating: 0, count: w.count)
    }

    var cellCount: Int { nx * ny * nz }

    @inline(__always)
    private static func clampSpeed(_ x: Float) -> Float {
        guard x.isFinite else { return 0 }
        return min(maxSpeed, max(-maxSpeed, x))
    }

    @inline(__always)
    private static func sanitizeNonNegative(_ x: Float, limit: Float = 500) -> Float {
        guard x.isFinite && x > 0 else { return 0 }
        return min(limit, x)
    }

    private static func parallelSlices(_ count: Int, parallel: Bool, _ body: @Sendable (Range<Int>) -> Void) {
        guard count > 0 else { return }
        let block = sliceBlock
        let blocks = (count + block - 1) / block
        #if canImport(Dispatch)
        if parallel && blocks > 1 && count >= 12 {
            DispatchQueue.concurrentPerform(iterations: blocks) { b in
                let lo = b * block
                let hi = min(count, lo + block)
                body(lo..<hi)
            }
            return
        }
        #endif
        for b in 0..<blocks {
            let lo = b * block
            let hi = min(count, lo + block)
            body(lo..<hi)
        }
    }

    /// Advance the domain by one fixed timestep `dt` (seconds).
    mutating func step(
        settings: SmokeVolume,
        domainPosition: D3,
        domainBasisX: D3,
        domainBasisY: D3,
        domainBasisZ: D3,
        domainScale: V3,
        emitters: [EvaluatedSmokeEmitter],
        obstacles: [SmokeObstacle],
        forceFields: [EvaluatedForceField],
        terrain: SmokeTerrainSampler?,
        dt: Float,
        time: Double,
        parallel: Bool = true, sparseScalars: Bool = true
    ) {
        let sx = max(Float(1e-4), abs(domainScale.x))
        let sy = max(Float(1e-4), abs(domainScale.y))
        let sz = max(Float(1e-4), abs(domainScale.z))
        let dx = sx / Float(nx)
        let dy = sy / Float(ny)
        let dz = sz / Float(nz)
        let invDx = 1.0 / dx
        let invDy = 1.0 / dy
        let invDz = 1.0 / dz
        let h = min(dx, min(dy, dz))
        let openBounds = settings.openBounds
        let closedFloor = settings.hasClosedFloor

        let origin = domainPosition
            - domainBasisX * (Double(sx) * 0.5)
            - domainBasisY * (Double(sy) * 0.5)
            - domainBasisZ * (Double(sz) * 0.5)
        let stepX = domainBasisX * Double(dx)
        let stepY = domainBasisY * Double(dy)
        let stepZ = domainBasisZ * Double(dz)

        // 1. Solid obstacle voxelization.
        updateSolids(
            obstacles: obstacles, terrain: terrain,
            origin: origin, stepX: stepX, stepY: stepY, stepZ: stepZ, parallel: parallel
        )

        if hasActiveContent || !emitters.isEmpty { prepareScratch() }

        // 2. Advect velocity (semi-Lagrangian) and scalars (clamped MacCormack) using current divergence-free velocity.
        let useBricks = sparseScalars && cellCount >= 32 * 32 * 32
        if hasActiveContent {
            let support = useBricks ? (scalarBricks ?? SmokeBricks(self)) : nil
            let work = SmokeTransport(state: self, support: support, displacement: V3(dt * invDx, dt * invDy, dt * invDz))
            transportReport = work.report
            if sTmp.count != work.cells { sTmp = [Float](repeating: 0, count: work.cells) }
            // The correction can trace back outside the work list. Reuse the
            // dense divergence plane there, with exact zero outside the halo.
            if !work.dense { divergence.withUnsafeMutableBufferPointer { $0.update(repeating: 0) } }
            advectVelocity(invDx: invDx, invDy: invDy, invDz: invDz, dt: dt, parallel: parallel)
            Self.advectScalar(
                &density, work: work, aux: &divergence, tmp: &sTmp, solid: solid, uVel: uTmp, vVel: vTmp, wVel: wTmp,
                nx: nx, ny: ny, nz: nz, invDx: invDx, invDy: invDy, invDz: invDz,
                dt: dt, openBounds: openBounds, closedFloor: closedFloor, parallel: parallel
            )
            Self.advectScalar(
                &temperature, work: work, aux: &divergence, tmp: &sTmp, solid: solid, uVel: uTmp, vVel: vTmp, wVel: wTmp,
                nx: nx, ny: ny, nz: nz, invDx: invDx, invDy: invDy, invDz: invDz,
                dt: dt, openBounds: openBounds, closedFloor: closedFloor, parallel: parallel
            )
            if settings.kind != .smoke {
                Self.advectScalar(
                    &fuel, work: work, aux: &divergence, tmp: &sTmp, solid: solid, uVel: uTmp, vVel: vTmp, wVel: wTmp,
                    nx: nx, ny: ny, nz: nz, invDx: invDx, invDy: invDy, invDz: invDz,
                    dt: dt, openBounds: openBounds, closedFloor: closedFloor, parallel: parallel
                )
            }
        }

        // 3. Inject emitters.
        if !emitters.isEmpty {
            applyEmitters(
                emitters, origin: origin, stepX: stepX, stepY: stepY, stepZ: stepZ,
                dt: dt, time: Float(time), parallel: parallel
            )
            hasActiveContent = true
        }

        guard hasActiveContent else {
            stepTick += 1
            return
        }

        // 4. Combustion.
        if settings.kind != .smoke {
            applyCombustion(settings: settings, dt: dt, parallel: parallel)
        }

        // 5. External forces: buoyancy, vorticity confinement, ForceFields.
        applyBuoyancy(buoyancy: settings.buoyancy, smokeWeight: settings.smokeWeight, dt: dt, parallel: parallel)
        if settings.vorticity > 0 {
            applyVorticityConfinement(
                strength: settings.vorticity, h: h, invDx: invDx, invDy: invDy, invDz: invDz,
                dt: dt, parallel: parallel
            )
        }
        if !forceFields.isEmpty {
            applyForceFields(
                forceFields, origin: origin, stepX: stepX, stepY: stepY, stepZ: stepZ,
                basisX: domainBasisX, basisY: domainBasisY, basisZ: domainBasisZ,
                dt: dt, time: time, parallel: parallel
            )
        }

        // 6. Optional viscosity & diffusion.
        if settings.viscosity > 0 {
            diffuseVelocity(viscosity: settings.viscosity, h: h, dt: dt, parallel: parallel)
        }
        if settings.diffusion > 0 {
            let a = settings.diffusion * dt / max(1e-6, h * h)
            if a > 1e-7 {
                Self.diffuseGrid(&density, scratch: &pressure, sx: nx, sy: ny, sz: nz, a: a, iterations: 6, parallel: parallel)
            }
        }

        // 7. Enforce boundaries & pressure projection (Red-Black Gauss-Seidel SOR).
        enforceVelocityBoundaries(openBounds: openBounds, closedFloor: closedFloor, parallel: parallel)
        preProjectionRMSDivergence = computeDivergence(invDx: invDx, invDy: invDy, invDz: invDz, parallel: parallel)
        projectPressure(
            iterations: settings.pressureIterations,
            invDx: invDx, invDy: invDy, invDz: invDz,
            openBounds: openBounds, closedFloor: closedFloor, parallel: parallel
        )
        enforceVelocityBoundaries(openBounds: openBounds, closedFloor: closedFloor, parallel: parallel)
        postProjectionRMSDivergence = computeDivergence(invDx: invDx, invDy: invDy, invDz: invDz, parallel: parallel)

        // 8. Decay & check whether domain still contains non-negligible activity.
        hasActiveContent = applyDecayAndCheckActive(
            dissolve: settings.dissolve, cooling: settings.cooling,
            dt: dt, hasEmitters: !emitters.isEmpty, parallel: parallel
        )

        scalarBricks = useBricks ? SmokeBricks(self) : nil
        stepTick += 1
        revision &+= 1
        cachedPacked = nil
    }

    // MARK: - Step 1: Solids

    private mutating func updateSolids(
        obstacles: [SmokeObstacle], terrain: SmokeTerrainSampler?,
        origin: D3, stepX: D3, stepY: D3, stepZ: D3, parallel: Bool
    ) {
        let nx = self.nx, ny = self.ny, nz = self.nz
        let strideZ = nx * ny
        if obstacles.isEmpty && terrain == nil {
            solid.withUnsafeMutableBufferPointer { buf in
                buf.update(repeating: 0)
            }
            return
        }
        solid.withUnsafeMutableBufferPointer { sBuf in
            density.withUnsafeMutableBufferPointer { dBuf in
                temperature.withUnsafeMutableBufferPointer { tBuf in
                    fuel.withUnsafeMutableBufferPointer { fBuf in
                        nonisolated(unsafe) let sp = sBuf.baseAddress!
                        nonisolated(unsafe) let dp = dBuf.baseAddress!
                        nonisolated(unsafe) let tp = tBuf.baseAddress!
                        nonisolated(unsafe) let fp = fBuf.baseAddress!
                        Self.parallelSlices(nz, parallel: parallel) { zRange in
                            for k in zRange {
                                let zOff = origin + stepZ * (Double(k) + 0.5)
                                let kBase = k * strideZ
                                for j in 0..<ny {
                                    let yzOff = zOff + stepY * (Double(j) + 0.5)
                                    let row = kBase + j * nx
                                    for i in 0..<nx {
                                        let p = yzOff + stepX * (Double(i) + 0.5)
                                        var blocked = false
                                        if let terrain, p.y <= terrain.heightAt(p.x, p.z) {
                                            blocked = true
                                        } else {
                                            for obs in obstacles {
                                                if obs.contains(p) {
                                                    blocked = true
                                                    break
                                                }
                                            }
                                        }
                                        let idx = row + i
                                        if blocked {
                                            sp[idx] = 1
                                            dp[idx] = 0
                                            tp[idx] = 0
                                            fp[idx] = 0
                                        } else {
                                            sp[idx] = 0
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

    // MARK: - Step 2: Advection

    @inline(__always)
    private static func sampleStaggered(
        _ field: UnsafePointer<Float>, sx: Int, sy: Int, sz: Int,
        _ gx: Float, _ gy: Float, _ gz: Float
    ) -> Float {
        let cx = min(Float(sx - 1) - 1e-4, max(0, gx))
        let cy = min(Float(sy - 1) - 1e-4, max(0, gy))
        let cz = min(Float(sz - 1) - 1e-4, max(0, gz))
        let i0 = Int(cx), j0 = Int(cy), k0 = Int(cz)
        let i1 = min(sx - 1, i0 + 1)
        let j1 = min(sy - 1, j0 + 1)
        let k1 = min(sz - 1, k0 + 1)
        let fx = cx - Float(i0), fy = cy - Float(j0), fz = cz - Float(k0)
        let strideZ = sx * sy
        let r00 = k0 * strideZ + j0 * sx
        let r10 = k0 * strideZ + j1 * sx
        let r01 = k1 * strideZ + j0 * sx
        let r11 = k1 * strideZ + j1 * sx
        let x00 = field[r00 + i0] + (field[r00 + i1] - field[r00 + i0]) * fx
        let x10 = field[r10 + i0] + (field[r10 + i1] - field[r10 + i0]) * fx
        let x01 = field[r01 + i0] + (field[r01 + i1] - field[r01 + i0]) * fx
        let x11 = field[r11 + i0] + (field[r11 + i1] - field[r11 + i0]) * fx
        let y0 = x00 + (x10 - x00) * fy
        let y1 = x01 + (x11 - x01) * fy
        return y0 + (y1 - y0) * fz
    }

    /// Sample a cell-centered scalar in continuous cell coordinates (cell `(i,j,k)` center is `(i+0.5, j+0.5, k+0.5)`).
    @inline(__always)
    private static func sampleCellScalar(
        _ field: UnsafePointer<Float>, _ solid: UnsafePointer<UInt8>,
        nx: Int, ny: Int, nz: Int,
        _ px: Float, _ py: Float, _ pz: Float,
        openBounds: Bool, closedFloor: Bool
    ) -> (value: Float, lo: Float, hi: Float, hitSolid: Bool) {
        if openBounds {
            if px < 0 || px > Float(nx) || py > Float(ny) || pz < 0 || pz > Float(nz) {
                return (0, 0, 0, false)
            }
            if !closedFloor && py < 0 {
                return (0, 0, 0, false)
            }
        }
        let gx = min(Float(nx - 1) - 1e-4, max(0, px - 0.5))
        let gy = min(Float(ny - 1) - 1e-4, max(0, py - 0.5))
        let gz = min(Float(nz - 1) - 1e-4, max(0, pz - 0.5))
        let i0 = Int(gx), j0 = Int(gy), k0 = Int(gz)
        let i1 = min(nx - 1, i0 + 1)
        let j1 = min(ny - 1, j0 + 1)
        let k1 = min(nz - 1, k0 + 1)
        let fx = gx - Float(i0), fy = gy - Float(j0), fz = gz - Float(k0)
        let strideZ = nx * ny
        let r00 = k0 * strideZ + j0 * nx
        let r10 = k0 * strideZ + j1 * nx
        let r01 = k1 * strideZ + j0 * nx
        let r11 = k1 * strideZ + j1 * nx
        let s000 = solid[r00 + i0], s100 = solid[r00 + i1]
        let s010 = solid[r10 + i0], s110 = solid[r10 + i1]
        let s001 = solid[r01 + i0], s101 = solid[r01 + i1]
        let s011 = solid[r11 + i0], s111 = solid[r11 + i1]
        let hitSolid = (s000 | s100 | s010 | s110 | s001 | s101 | s011 | s111) != 0
        let c000 = field[r00 + i0], c100 = field[r00 + i1]
        let c010 = field[r10 + i0], c110 = field[r10 + i1]
        let c001 = field[r01 + i0], c101 = field[r01 + i1]
        let c011 = field[r11 + i0], c111 = field[r11 + i1]
        let x00 = c000 + (c100 - c000) * fx
        let x10 = c010 + (c110 - c010) * fx
        let x01 = c001 + (c101 - c001) * fx
        let x11 = c011 + (c111 - c011) * fx
        let y0 = x00 + (x10 - x00) * fy
        let y1 = x01 + (x11 - x01) * fy
        let val = y0 + (y1 - y0) * fz
        let lo0 = min(min(c000, c100), min(c010, c110))
        let lo1 = min(min(c001, c101), min(c011, c111))
        let hi0 = max(max(c000, c100), max(c010, c110))
        let hi1 = max(max(c001, c101), max(c011, c111))
        return (val, min(lo0, lo1), max(hi0, hi1), hitSolid)
    }

    private mutating func advectVelocity(invDx: Float, invDy: Float, invDz: Float, dt: Float, parallel: Bool) {
        let nx = self.nx, ny = self.ny, nz = self.nz
        let ux = nx + 1, vy = ny + 1, wz = nz + 1
        let dtx = dt * invDx, dty = dt * invDy, dtz = dt * invDz
        u.withUnsafeBufferPointer { uIn in
            v.withUnsafeBufferPointer { vIn in
                w.withUnsafeBufferPointer { wIn in
                    uTmp.withUnsafeMutableBufferPointer { uOut in
                        vTmp.withUnsafeMutableBufferPointer { vOut in
                            wTmp.withUnsafeMutableBufferPointer { wOut in
                                nonisolated(unsafe) let up = uIn.baseAddress!
                                nonisolated(unsafe) let vp = vIn.baseAddress!
                                nonisolated(unsafe) let wp = wIn.baseAddress!
                                nonisolated(unsafe) let uo = uOut.baseAddress!
                                nonisolated(unsafe) let vo = vOut.baseAddress!
                                nonisolated(unsafe) let wo = wOut.baseAddress!

                                // Advect u at (i, j + 0.5, k + 0.5)
                                let uStrideZ = ux * ny
                                Self.parallelSlices(nz, parallel: parallel) { zRange in
                                    for k in zRange {
                                        let fk = Float(k) + 0.5
                                        let kBase = k * uStrideZ
                                        for j in 0..<ny {
                                            let fj = Float(j) + 0.5
                                            let row = kBase + j * ux
                                            for i in 0..<ux {
                                                let fi = Float(i)
                                                let vx = up[row + i]
                                                let vyVal = Self.sampleStaggered(vp, sx: nx, sy: vy, sz: nz, fi - 0.5, fj, fk - 0.5)
                                                let vzVal = Self.sampleStaggered(wp, sx: nx, sy: ny, sz: wz, fi - 0.5, fj - 0.5, fk)
                                                let px = fi - dtx * vx
                                                let py = Float(j) - dty * vyVal
                                                let pz = Float(k) - dtz * vzVal
                                                uo[row + i] = Self.clampSpeed(Self.sampleStaggered(up, sx: ux, sy: ny, sz: nz, px, py, pz))
                                            }
                                        }
                                    }
                                }

                                // Advect v at (i + 0.5, j, k + 0.5)
                                let vStrideZ = nx * vy
                                Self.parallelSlices(nz, parallel: parallel) { zRange in
                                    for k in zRange {
                                        let fk = Float(k) + 0.5
                                        let kBase = k * vStrideZ
                                        for j in 0..<vy {
                                            let fj = Float(j)
                                            let row = kBase + j * nx
                                            for i in 0..<nx {
                                                let fi = Float(i) + 0.5
                                                let vx = Self.sampleStaggered(up, sx: ux, sy: ny, sz: nz, fi, fj - 0.5, fk - 0.5)
                                                let vyVal = vp[row + i]
                                                let vzVal = Self.sampleStaggered(wp, sx: nx, sy: ny, sz: wz, fi - 0.5, fj - 0.5, fk)
                                                let px = Float(i) - dtx * vx
                                                let py = fj - dty * vyVal
                                                let pz = Float(k) - dtz * vzVal
                                                vo[row + i] = Self.clampSpeed(Self.sampleStaggered(vp, sx: nx, sy: vy, sz: nz, px, py, pz))
                                            }
                                        }
                                    }
                                }

                                // Advect w at (i + 0.5, j + 0.5, k)
                                let wStrideZ = nx * ny
                                Self.parallelSlices(wz, parallel: parallel) { zRange in
                                    for k in zRange {
                                        let fk = Float(k)
                                        let kBase = k * wStrideZ
                                        for j in 0..<ny {
                                            let fj = Float(j) + 0.5
                                            let row = kBase + j * nx
                                            for i in 0..<nx {
                                                let fi = Float(i) + 0.5
                                                let vx = Self.sampleStaggered(up, sx: ux, sy: ny, sz: nz, fi, fj - 0.5, fk - 0.5)
                                                let vyVal = Self.sampleStaggered(vp, sx: nx, sy: vy, sz: nz, fi - 0.5, fj, fk - 0.5)
                                                let vzVal = wp[row + i]
                                                let px = Float(i) - dtx * vx
                                                let py = Float(j) - dty * vyVal
                                                let pz = fk - dtz * vzVal
                                                wo[row + i] = Self.clampSpeed(Self.sampleStaggered(wp, sx: nx, sy: ny, sz: wz, px, py, pz))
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
        swap(&u, &uTmp)
        swap(&v, &vTmp)
        swap(&w, &wTmp)
    }

    private static func forEachBrick(
        _ work: SmokeTransport, parallel: Bool, _ visit: @Sendable (SmokeTransport.Brick) -> Void
    ) {
        parallelSlices(work.bricks.count, parallel: parallel) { block in
            for i in block { visit(work.bricks[i]) }
        }
    }

    private static func advectScalar(
        _ field: inout [Float], work: SmokeTransport, aux sAux: inout [Float], tmp sTmp: inout [Float],
        solid: [UInt8], uVel uTmp: [Float], vVel vTmp: [Float], wVel wTmp: [Float],
        nx: Int, ny: Int, nz: Int, invDx: Float, invDy: Float, invDz: Float,
        dt: Float, openBounds: Bool, closedFloor: Bool, parallel: Bool
    ) {
        guard !work.bricks.isEmpty else { return }
        let ux = nx + 1, vy = ny + 1
        let strideZ = nx * ny
        let uStrideZ = ux * ny
        let vStrideZ = nx * vy
        let dtx = dt * invDx, dty = dt * invDy, dtz = dt * invDz

        // Pass 1: forward semi-Lagrangian into sAux using previous velocity (stored in uTmp, vTmp, wTmp after swap).
        field.withUnsafeBufferPointer { fIn in
            solid.withUnsafeBufferPointer { sIn in
                uTmp.withUnsafeBufferPointer { uIn in
                    vTmp.withUnsafeBufferPointer { vIn in
                        wTmp.withUnsafeBufferPointer { wIn in
                            sAux.withUnsafeMutableBufferPointer { auxOut in
                                nonisolated(unsafe) let fp = fIn.baseAddress!
                                nonisolated(unsafe) let sp = sIn.baseAddress!
                                nonisolated(unsafe) let up = uIn.baseAddress!
                                nonisolated(unsafe) let vp = vIn.baseAddress!
                                nonisolated(unsafe) let wp = wIn.baseAddress!
                                nonisolated(unsafe) let ap = auxOut.baseAddress!
                                Self.forEachBrick(work, parallel: parallel) { brick in
                                    for k in brick.z {
                                        let fk = Float(k) + 0.5
                                        let kBase = k * strideZ
                                        let ukBase = k * uStrideZ
                                        let vkBase = k * vStrideZ
                                        for j in brick.y {
                                            let fj = Float(j) + 0.5
                                            let row = kBase + j * nx
                                            let uRow = ukBase + j * ux
                                            let vRow = vkBase + j * nx
                                            for i in brick.x {
                                                let idx = row + i
                                                if sp[idx] != 0 {
                                                    ap[idx] = 0
                                                    continue
                                                }
                                                let vx = 0.5 * (up[uRow + i] + up[uRow + i + 1])
                                                let vyVal = 0.5 * (vp[vRow + i] + vp[vRow + nx + i])
                                                let vzVal = 0.5 * (wp[idx] + wp[idx + strideZ])
                                                let px = Float(i) + 0.5 - dtx * vx
                                                let py = fj - dty * vyVal
                                                let pz = fk - dtz * vzVal
                                                let sample = Self.sampleCellScalar(
                                                    fp, sp, nx: nx, ny: ny, nz: nz,
                                                    px, py, pz, openBounds: openBounds, closedFloor: closedFloor
                                                )
                                                ap[idx] = sample.value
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

        // Pass 2: MacCormack correction clamped to donor 8-cell min/max into sTmp.
        field.withUnsafeBufferPointer { fIn in
            sAux.withUnsafeBufferPointer { auxIn in
                solid.withUnsafeBufferPointer { sIn in
                    uTmp.withUnsafeBufferPointer { uIn in
                        vTmp.withUnsafeBufferPointer { vIn in
                            wTmp.withUnsafeBufferPointer { wIn in
                                sTmp.withUnsafeMutableBufferPointer { outBuf in
                                    nonisolated(unsafe) let fp = fIn.baseAddress!
                                    nonisolated(unsafe) let ap = auxIn.baseAddress!
                                    nonisolated(unsafe) let sp = sIn.baseAddress!
                                    nonisolated(unsafe) let up = uIn.baseAddress!
                                    nonisolated(unsafe) let vp = vIn.baseAddress!
                                    nonisolated(unsafe) let wp = wIn.baseAddress!
                                    nonisolated(unsafe) let op = outBuf.baseAddress!
                                    Self.forEachBrick(work, parallel: parallel) { brick in
                                        for k in brick.z {
                                            let fk = Float(k) + 0.5
                                            let kBase = k * strideZ
                                            let ukBase = k * uStrideZ
                                            let vkBase = k * vStrideZ
                                            for j in brick.y {
                                                let fj = Float(j) + 0.5
                                                let row = kBase + j * nx
                                                let uRow = ukBase + j * ux
                                                let vRow = vkBase + j * nx
                                                let outRow = brick.row(j, k)
                                                for i in brick.x {
                                                    let idx = row + i
                                                    if sp[idx] != 0 {
                                                        op[outRow + i] = 0
                                                        continue
                                                    }
                                                    let phiHat = ap[idx]
                                                    let vx = 0.5 * (up[uRow + i] + up[uRow + i + 1])
                                                    let vyVal = 0.5 * (vp[vRow + i] + vp[vRow + nx + i])
                                                    let vzVal = 0.5 * (wp[idx] + wp[idx + strideZ])
                                                    let fi = Float(i) + 0.5
                                                    let px = fi - dtx * vx
                                                    let py = fj - dty * vyVal
                                                    let pz = fk - dtz * vzVal
                                                    let donor = Self.sampleCellScalar(
                                                        fp, sp, nx: nx, ny: ny, nz: nz,
                                                        px, py, pz, openBounds: openBounds, closedFloor: closedFloor
                                                    )
                                                    if donor.hitSolid {
                                                        op[outRow + i] = Self.sanitizeNonNegative(phiHat)
                                                        continue
                                                    }
                                                    let qx = fi + dtx * vx
                                                    let qy = fj + dty * vyVal
                                                    let qz = fk + dtz * vzVal
                                                    let back = Self.sampleCellScalar(
                                                        ap, sp, nx: nx, ny: ny, nz: nz,
                                                        qx, qy, qz, openBounds: openBounds, closedFloor: closedFloor
                                                    )
                                                    let corrected = phiHat + 0.5 * (fp[idx] - back.value)
                                                    let clamped = min(donor.hi, max(donor.lo, corrected))
                                                    op[outRow + i] = Self.sanitizeNonNegative(clamped)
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
        }
        if work.dense {
            swap(&field, &sTmp)
        } else {
            // Every nonzero source cell is also in the work list, so inactive
            // rows in the carried field already contain exactly zero.
            field.withUnsafeMutableBufferPointer { out in
                sTmp.withUnsafeBufferPointer { packed in
                    nonisolated(unsafe) let dst = out.baseAddress!
                    nonisolated(unsafe) let src = packed.baseAddress!
                    Self.forEachBrick(work, parallel: parallel) { brick in
                        for k in brick.z {
                            for j in brick.y {
                                let i = brick.x.lowerBound
                                let row = (k * ny + j) * nx + i
                                (dst + row).update(from: src + (brick.row(j, k) + i), count: brick.x.count)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Step 3: Emitters

    private mutating func applyEmitters(
        _ emitters: [EvaluatedSmokeEmitter],
        origin: D3, stepX: D3, stepY: D3, stepZ: D3,
        dt: Float, time: Float, parallel: Bool
    ) {
        let nx = self.nx, ny = self.ny, nz = self.nz
        let strideZ = nx * ny
        solid.withUnsafeBufferPointer { sIn in
            density.withUnsafeMutableBufferPointer { dBuf in
                temperature.withUnsafeMutableBufferPointer { tBuf in
                    fuel.withUnsafeMutableBufferPointer { fBuf in
                        nonisolated(unsafe) let sp = sIn.baseAddress!
                        nonisolated(unsafe) let dp = dBuf.baseAddress!
                        nonisolated(unsafe) let tp = tBuf.baseAddress!
                        nonisolated(unsafe) let fp = fBuf.baseAddress!
                        Self.parallelSlices(nz, parallel: parallel) { zRange in
                            for k in zRange {
                                let zOff = origin + stepZ * (Double(k) + 0.5)
                                let kBase = k * strideZ
                                for j in 0..<ny {
                                    let yzOff = zOff + stepY * (Double(j) + 0.5)
                                    let row = kBase + j * nx
                                    for i in 0..<nx {
                                        let idx = row + i
                                        if sp[idx] != 0 { continue }
                                        let p = yzOff + stepX * (Double(i) + 0.5)
                                        var dVal = dp[idx]
                                        var tVal = tp[idx]
                                        var fVal = fp[idx]
                                        for e in emitters {
                                            let w = e.weight(at: p, time: time)
                                            guard w > 0 else { continue }
                                            let alpha = 1.0 - expf(-e.emitter.rate * dt)
                                            let td = e.emitter.density * w
                                            if td > dVal { dVal += (td - dVal) * alpha }
                                            let tt = e.emitter.temperature * w
                                            if tt > tVal { tVal += (tt - tVal) * alpha }
                                            let tf = e.emitter.fuel * w
                                            if tf > fVal { fVal += (tf - fVal) * alpha }
                                        }
                                        dp[idx] = dVal
                                        tp[idx] = tVal
                                        fp[idx] = fVal
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // Gather emitter velocities directly onto MAC faces (race-free).
        let ux = nx + 1, vy = ny + 1, wz = nz + 1
        let uStrideZ = ux * ny
        u.withUnsafeMutableBufferPointer { uBuf in
            nonisolated(unsafe) let up = uBuf.baseAddress!
            Self.parallelSlices(nz, parallel: parallel) { zRange in
                for k in zRange {
                    let zOff = origin + stepZ * (Double(k) + 0.5)
                    let kBase = k * uStrideZ
                    for j in 0..<ny {
                        let yzOff = zOff + stepY * (Double(j) + 0.5)
                        let row = kBase + j * ux
                        for i in 0..<ux {
                            let p = yzOff + stepX * Double(i)
                            var vel = up[row + i]
                            for e in emitters {
                                let w = e.weight(at: p, time: time)
                                guard w > 0 else { continue }
                                let alpha = (1.0 - expf(-e.emitter.rate * dt)) * min(1, w)
                                let swirl = (SmokeNoise.value3D(Float(p.x) * 4.6, Float(p.y) * 4.6 - time * 2.8, Float(p.z) * 4.6, seed: e.seed &+ 11) - 0.5) * e.emitter.resolvedNoise * 2.6
                                vel += (e.localVelocity.x + swirl - vel) * alpha
                            }
                            up[row + i] = Self.clampSpeed(vel)
                        }
                    }
                }
            }
        }
        let vStrideZ = nx * vy
        v.withUnsafeMutableBufferPointer { vBuf in
            nonisolated(unsafe) let vp = vBuf.baseAddress!
            Self.parallelSlices(nz, parallel: parallel) { zRange in
                for k in zRange {
                    let zOff = origin + stepZ * (Double(k) + 0.5)
                    let kBase = k * vStrideZ
                    for j in 0..<vy {
                        let yzOff = zOff + stepY * Double(j)
                        let row = kBase + j * nx
                        for i in 0..<nx {
                            let p = yzOff + stepX * (Double(i) + 0.5)
                            var vel = vp[row + i]
                            for e in emitters {
                                let w = e.weight(at: p, time: time)
                                guard w > 0 else { continue }
                                let alpha = (1.0 - expf(-e.emitter.rate * dt)) * min(1, w)
                                vel += (e.localVelocity.y - vel) * alpha
                            }
                            vp[row + i] = Self.clampSpeed(vel)
                        }
                    }
                }
            }
        }
        w.withUnsafeMutableBufferPointer { wBuf in
            nonisolated(unsafe) let wp = wBuf.baseAddress!
            Self.parallelSlices(wz, parallel: parallel) { zRange in
                for k in zRange {
                    let zOff = origin + stepZ * Double(k)
                    let kBase = k * strideZ
                    for j in 0..<ny {
                        let yzOff = zOff + stepY * (Double(j) + 0.5)
                        let row = kBase + j * nx
                        for i in 0..<nx {
                            let p = yzOff + stepX * (Double(i) + 0.5)
                            var vel = wp[row + i]
                            for e in emitters {
                                let wVal = e.weight(at: p, time: time)
                                guard wVal > 0 else { continue }
                                let alpha = (1.0 - expf(-e.emitter.rate * dt)) * min(1, wVal)
                                let swirl = (SmokeNoise.value3D(Float(p.x) * 4.6 + 19.1, Float(p.y) * 4.6 - time * 2.8, Float(p.z) * 4.6, seed: e.seed &+ 29) - 0.5) * e.emitter.resolvedNoise * 2.6
                                vel += (e.localVelocity.z + swirl - vel) * alpha
                            }
                            wp[row + i] = Self.clampSpeed(vel)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Step 4: Combustion

    private mutating func applyCombustion(settings: SmokeVolume, dt: Float, parallel: Bool) {
        let nx = self.nx, ny = self.ny, nz = self.nz
        let strideZ = nx * ny
        let burnFactor = min(1.0, settings.burnRate * dt)
        let heat = settings.heatRelease
        let soot = settings.kind == .fireAndSmoke ? settings.sootYield : 0
        solid.withUnsafeBufferPointer { sIn in
            fuel.withUnsafeMutableBufferPointer { fBuf in
                temperature.withUnsafeMutableBufferPointer { tBuf in
                    density.withUnsafeMutableBufferPointer { dBuf in
                        nonisolated(unsafe) let sp = sIn.baseAddress!
                        nonisolated(unsafe) let fp = fBuf.baseAddress!
                        nonisolated(unsafe) let tp = tBuf.baseAddress!
                        nonisolated(unsafe) let dp = dBuf.baseAddress!
                        Self.parallelSlices(nz, parallel: parallel) { zRange in
                            for k in zRange {
                                let lo = k * strideZ
                                let hi = lo + strideZ
                                for idx in lo..<hi {
                                    if sp[idx] != 0 { continue }
                                    let fVal = fp[idx]
                                    let tVal = tp[idx]
                                    if fVal > 0 && tVal > 0.2 {
                                        let burned = min(fVal, burnFactor * fVal)
                                        fp[idx] = fVal - burned
                                        tp[idx] = min(20.0, tVal + burned * heat)
                                        if soot > 0 {
                                            dp[idx] = min(50.0, dp[idx] + burned * soot)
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

    // MARK: - Step 5: Buoyancy, Vorticity Confinement, ForceFields

    private mutating func applyBuoyancy(buoyancy: Float, smokeWeight: Float, dt: Float, parallel: Bool) {
        guard buoyancy != 0 || smokeWeight != 0 else { return }
        let nx = self.nx, ny = self.ny, nz = self.nz
        let vy = ny + 1
        let strideZ = nx * ny
        let vStrideZ = nx * vy
        density.withUnsafeBufferPointer { dIn in
            temperature.withUnsafeBufferPointer { tIn in
                solid.withUnsafeBufferPointer { sIn in
                    v.withUnsafeMutableBufferPointer { vBuf in
                        nonisolated(unsafe) let dp = dIn.baseAddress!
                        nonisolated(unsafe) let tp = tIn.baseAddress!
                        nonisolated(unsafe) let sp = sIn.baseAddress!
                        nonisolated(unsafe) let vp = vBuf.baseAddress!
                        Self.parallelSlices(nz, parallel: parallel) { zRange in
                            for k in zRange {
                                let ck = k * strideZ
                                let vk = k * vStrideZ
                                for j in 1..<ny {
                                    let belowRow = ck + (j - 1) * nx
                                    let aboveRow = ck + j * nx
                                    let vRow = vk + j * nx
                                    for i in 0..<nx {
                                        let b = belowRow + i
                                        let a = aboveRow + i
                                        if sp[b] != 0 || sp[a] != 0 { continue }
                                        let dAvg = 0.5 * (dp[b] + dp[a])
                                        let tAvg = 0.5 * (tp[b] + tp[a])
                                        let accel = -smokeWeight * dAvg + buoyancy * tAvg
                                        vp[vRow + i] = Self.clampSpeed(vp[vRow + i] + dt * accel)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private mutating func applyVorticityConfinement(
        strength: Float, h: Float, invDx: Float, invDy: Float, invDz: Float,
        dt: Float, parallel: Bool
    ) {
        let nx = self.nx, ny = self.ny, nz = self.nz
        guard nx >= 3 && ny >= 3 && nz >= 3 else { return }
        let ux = nx + 1, vy = ny + 1
        let strideZ = nx * ny
        let uStrideZ = ux * ny
        let vStrideZ = nx * vy
        let halfInvDx = 0.5 * invDx
        let halfInvDy = 0.5 * invDy
        let halfInvDz = 0.5 * invDz
        let coeff = strength * h * dt

        // Advection has finished reading the previous velocities. Their staggered
        // buffers each fit a cell-centered field. Reuse them for curl and the
        // pressure buffer (cleared before projection) for its magnitude.
        u.withUnsafeBufferPointer { uIn in
            v.withUnsafeBufferPointer { vIn in
                w.withUnsafeBufferPointer { wIn in
                    solid.withUnsafeBufferPointer { sIn in
                        uTmp.withUnsafeMutableBufferPointer { fxBuf in
                            vTmp.withUnsafeMutableBufferPointer { fyBuf in
                                wTmp.withUnsafeMutableBufferPointer { fzBuf in
                                    pressure.withUnsafeMutableBufferPointer { mBuf in
                                        nonisolated(unsafe) let up = uIn.baseAddress!
                                        nonisolated(unsafe) let vp = vIn.baseAddress!
                                        nonisolated(unsafe) let wp = wIn.baseAddress!
                                        nonisolated(unsafe) let sp = sIn.baseAddress!
                                        nonisolated(unsafe) let fxp = fxBuf.baseAddress!
                                        nonisolated(unsafe) let fyp = fyBuf.baseAddress!
                                        nonisolated(unsafe) let fzp = fzBuf.baseAddress!
                                        nonisolated(unsafe) let mp = mBuf.baseAddress!

                                        Self.parallelSlices(nz, parallel: parallel) { zRange in
                                            @inline(__always)
                                            func uCell(_ i: Int, _ j: Int, _ k: Int) -> Float {
                                                let r = k * uStrideZ + j * ux + i
                                                return 0.5 * (up[r] + up[r + 1])
                                            }
                                            @inline(__always)
                                            func vCell(_ i: Int, _ j: Int, _ k: Int) -> Float {
                                                let r = k * vStrideZ + j * nx + i
                                                return 0.5 * (vp[r] + vp[r + nx])
                                            }
                                            @inline(__always)
                                            func wCell(_ i: Int, _ j: Int, _ k: Int) -> Float {
                                                let r = k * strideZ + j * nx + i
                                                return 0.5 * (wp[r] + wp[r + strideZ])
                                            }
                                            for k in zRange {
                                                let kBase = k * strideZ
                                                let interiorZ = k > 0 && k < nz - 1
                                                for j in 0..<ny {
                                                    let row = kBase + j * nx
                                                    let interiorY = j > 0 && j < ny - 1
                                                    for i in 0..<nx {
                                                        let idx = row + i
                                                        if !interiorZ || !interiorY || i == 0 || i == nx - 1 || sp[idx] != 0 {
                                                            fxp[idx] = 0; fyp[idx] = 0; fzp[idx] = 0; mp[idx] = 0
                                                            continue
                                                        }
                                                        let dwdy = (wCell(i, j + 1, k) - wCell(i, j - 1, k)) * halfInvDy
                                                        let dvdz = (vCell(i, j, k + 1) - vCell(i, j, k - 1)) * halfInvDz
                                                        let dudz = (uCell(i, j, k + 1) - uCell(i, j, k - 1)) * halfInvDz
                                                        let dwdx = (wCell(i + 1, j, k) - wCell(i - 1, j, k)) * halfInvDx
                                                        let dvdx = (vCell(i + 1, j, k) - vCell(i - 1, j, k)) * halfInvDx
                                                        let dudy = (uCell(i, j + 1, k) - uCell(i, j - 1, k)) * halfInvDy
                                                        let cx = dwdy - dvdz
                                                        let cy = dudz - dwdx
                                                        let cz = dvdx - dudy
                                                        fxp[idx] = cx
                                                        fyp[idx] = cy
                                                        fzp[idx] = cz
                                                        mp[idx] = (cx * cx + cy * cy + cz * cz).squareRoot()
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
            }
        }

        // Pass 2 reads neighboring magnitudes, but only this cell's curl.
        // Overwrite curl in place so scalar scratch can remain brick-sized.
        uTmp.withUnsafeMutableBufferPointer { cxIn in
            vTmp.withUnsafeMutableBufferPointer { cyIn in
                wTmp.withUnsafeMutableBufferPointer { czIn in
                    pressure.withUnsafeBufferPointer { mIn in
                        nonisolated(unsafe) let xp = cxIn.baseAddress!
                        nonisolated(unsafe) let yp = cyIn.baseAddress!
                        nonisolated(unsafe) let zp = czIn.baseAddress!
                        nonisolated(unsafe) let mp = mIn.baseAddress!
                        Self.parallelSlices(nz, parallel: parallel) { zRange in
                            for k in zRange {
                                let kBase = k * strideZ
                                let interiorZ = k > 0 && k < nz - 1
                                for j in 0..<ny {
                                    let row = kBase + j * nx
                                    let interiorY = j > 0 && j < ny - 1
                                    for i in 0..<nx {
                                        let idx = row + i
                                        if !interiorZ || !interiorY || i == 0 || i == nx - 1 {
                                            xp[idx] = 0; yp[idx] = 0; zp[idx] = 0
                                            continue
                                        }
                                        let gx = (mp[idx + 1] - mp[idx - 1]) * halfInvDx
                                        let gy = (mp[idx + nx] - mp[idx - nx]) * halfInvDy
                                        let gz = (mp[idx + strideZ] - mp[idx - strideZ]) * halfInvDz
                                        let len = (gx * gx + gy * gy + gz * gz).squareRoot()
                                        guard len > 1e-5 else {
                                            xp[idx] = 0; yp[idx] = 0; zp[idx] = 0
                                            continue
                                        }
                                        let inv = coeff / len
                                        let nxv = gx * inv
                                        let nyv = gy * inv
                                        let nzv = gz * inv
                                        let ox = xp[idx], oy = yp[idx], oz = zp[idx]
                                        xp[idx] = nyv * oz - nzv * oy
                                        yp[idx] = nzv * ox - nxv * oz
                                        zp[idx] = nxv * oy - nyv * ox
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // Pass 3: gather cell-centered velocity impulse onto MAC faces.
        Self.gatherCellImpulseToFaces(
            u: &u, v: &v, w: &w, ax: uTmp, ay: vTmp, az: wTmp,
            nx: nx, ny: ny, nz: nz, parallel: parallel
        )
    }

    private mutating func applyForceFields(
        _ fields: [EvaluatedForceField],
        origin: D3, stepX: D3, stepY: D3, stepZ: D3,
        basisX: D3, basisY: D3, basisZ: D3,
        dt: Float, time: Double, parallel: Bool
    ) {
        let nx = self.nx, ny = self.ny, nz = self.nz
        let ux = nx + 1, vy = ny + 1
        let strideZ = nx * ny
        let uStrideZ = ux * ny
        let vStrideZ = nx * vy
        let dtDouble = Double(dt)
        u.withUnsafeBufferPointer { uIn in
            v.withUnsafeBufferPointer { vIn in
                w.withUnsafeBufferPointer { wIn in
                    solid.withUnsafeBufferPointer { sIn in
                        uTmp.withUnsafeMutableBufferPointer { fxBuf in
                            vTmp.withUnsafeMutableBufferPointer { fyBuf in
                                wTmp.withUnsafeMutableBufferPointer { fzBuf in
                                    nonisolated(unsafe) let up = uIn.baseAddress!
                                    nonisolated(unsafe) let vp = vIn.baseAddress!
                                    nonisolated(unsafe) let wp = wIn.baseAddress!
                                    nonisolated(unsafe) let sp = sIn.baseAddress!
                                    nonisolated(unsafe) let fxp = fxBuf.baseAddress!
                                    nonisolated(unsafe) let fyp = fyBuf.baseAddress!
                                    nonisolated(unsafe) let fzp = fzBuf.baseAddress!
                                    Self.parallelSlices(nz, parallel: parallel) { zRange in
                                        for k in zRange {
                                            let zOff = origin + stepZ * (Double(k) + 0.5)
                                            let kBase = k * strideZ
                                            let ukBase = k * uStrideZ
                                            let vkBase = k * vStrideZ
                                            for j in 0..<ny {
                                                let yzOff = zOff + stepY * (Double(j) + 0.5)
                                                let row = kBase + j * nx
                                                let uRow = ukBase + j * ux
                                                let vRow = vkBase + j * nx
                                                for i in 0..<nx {
                                                    let idx = row + i
                                                    if sp[idx] != 0 {
                                                        fxp[idx] = 0; fyp[idx] = 0; fzp[idx] = 0
                                                        continue
                                                    }
                                                    let p = yzOff + stepX * (Double(i) + 0.5)
                                                    let lvx = Double(0.5 * (up[uRow + i] + up[uRow + i + 1]))
                                                    let lvy = Double(0.5 * (vp[vRow + i] + vp[vRow + nx + i]))
                                                    let lvz = Double(0.5 * (wp[idx] + wp[idx + strideZ]))
                                                    let wVel = basisX * lvx + basisY * lvy + basisZ * lvz
                                                    let force = ForceField.netForce(fields, at: p, velocity: wVel, mass: 1.0, time: time, dt: dtDouble)
                                                    let lx = force.x * basisX.x + force.y * basisX.y + force.z * basisX.z
                                                    let ly = force.x * basisY.x + force.y * basisY.y + force.z * basisY.z
                                                    let lz = force.x * basisZ.x + force.y * basisZ.y + force.z * basisZ.z
                                                    fxp[idx] = Float(lx) * dt
                                                    fyp[idx] = Float(ly) * dt
                                                    fzp[idx] = Float(lz) * dt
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
        }
        Self.gatherCellImpulseToFaces(
            u: &u, v: &v, w: &w, ax: uTmp, ay: vTmp, az: wTmp,
            nx: nx, ny: ny, nz: nz, parallel: parallel
        )
    }

    private static func gatherCellImpulseToFaces(
        u: inout [Float], v: inout [Float], w: inout [Float],
        ax: [Float], ay: [Float], az: [Float],
        nx: Int, ny: Int, nz: Int, parallel: Bool
    ) {
        let ux = nx + 1, vy = ny + 1
        let strideZ = nx * ny
        let uStrideZ = ux * ny
        let vStrideZ = nx * vy
        ax.withUnsafeBufferPointer { axIn in
            ay.withUnsafeBufferPointer { ayIn in
                az.withUnsafeBufferPointer { azIn in
                    u.withUnsafeMutableBufferPointer { uBuf in
                        v.withUnsafeMutableBufferPointer { vBuf in
                            w.withUnsafeMutableBufferPointer { wBuf in
                                nonisolated(unsafe) let axp = axIn.baseAddress!
                                nonisolated(unsafe) let ayp = ayIn.baseAddress!
                                nonisolated(unsafe) let azp = azIn.baseAddress!
                                nonisolated(unsafe) let up = uBuf.baseAddress!
                                nonisolated(unsafe) let vp = vBuf.baseAddress!
                                nonisolated(unsafe) let wp = wBuf.baseAddress!
                                Self.parallelSlices(nz, parallel: parallel) { zRange in
                                    for k in zRange {
                                        let ck = k * strideZ
                                        let uk = k * uStrideZ
                                        let vk = k * vStrideZ
                                        for j in 0..<ny {
                                            let cRow = ck + j * nx
                                            let uRow = uk + j * ux
                                            for i in 1..<nx {
                                                let dv = 0.5 * (axp[cRow + i - 1] + axp[cRow + i])
                                                up[uRow + i] = Self.clampSpeed(up[uRow + i] + dv)
                                            }
                                        }
                                        for j in 1..<ny {
                                            let bRow = ck + (j - 1) * nx
                                            let aRow = ck + j * nx
                                            let vRow = vk + j * nx
                                            for i in 0..<nx {
                                                let dv = 0.5 * (ayp[bRow + i] + ayp[aRow + i])
                                                vp[vRow + i] = Self.clampSpeed(vp[vRow + i] + dv)
                                            }
                                        }
                                        if k > 0 {
                                            let prevK = (k - 1) * strideZ
                                            for idx in 0..<strideZ {
                                                let dv = 0.5 * (azp[prevK + idx] + azp[ck + idx])
                                                wp[ck + idx] = Self.clampSpeed(wp[ck + idx] + dv)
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
    }

    // MARK: - Step 6: Optional Diffusion / Viscosity (Jacobi)

    private mutating func diffuseVelocity(viscosity: Float, h: Float, dt: Float, parallel: Bool) {
        let a = viscosity * dt / max(1e-6, h * h)
        guard a > 1e-7 else { return }
        Self.diffuseGrid(&u, scratch: &uTmp, sx: nx + 1, sy: ny, sz: nz, a: a, iterations: 6, parallel: parallel)
        Self.diffuseGrid(&v, scratch: &vTmp, sx: nx, sy: ny + 1, sz: nz, a: a, iterations: 6, parallel: parallel)
        Self.diffuseGrid(&w, scratch: &wTmp, sx: nx, sy: ny, sz: nz + 1, a: a, iterations: 6, parallel: parallel)
    }

    private static func diffuseGrid(
        _ field: inout [Float], scratch: inout [Float],
        sx: Int, sy: Int, sz: Int, a: Float, iterations: Int, parallel: Bool
    ) {
        let strideZ = sx * sy
        for _ in 0..<iterations {
            field.withUnsafeBufferPointer { fIn in
                scratch.withUnsafeMutableBufferPointer { fOut in
                    nonisolated(unsafe) let ip = fIn.baseAddress!
                    nonisolated(unsafe) let op = fOut.baseAddress!
                    Self.parallelSlices(sz, parallel: parallel) { zRange in
                        for k in zRange {
                            let kBase = k * strideZ
                            for j in 0..<sy {
                                let row = kBase + j * sx
                                for i in 0..<sx {
                                    let idx = row + i
                                    var sum: Float = 0
                                    var cnt: Float = 0
                                    if i > 0 { sum += ip[idx - 1]; cnt += 1 }
                                    if i + 1 < sx { sum += ip[idx + 1]; cnt += 1 }
                                    if j > 0 { sum += ip[idx - sx]; cnt += 1 }
                                    if j + 1 < sy { sum += ip[idx + sx]; cnt += 1 }
                                    if k > 0 { sum += ip[idx - strideZ]; cnt += 1 }
                                    if k + 1 < sz { sum += ip[idx + strideZ]; cnt += 1 }
                                    op[idx] = (ip[idx] + a * sum) / (1.0 + a * cnt)
                                }
                            }
                        }
                    }
                }
            }
            swap(&field, &scratch)
        }
    }

    // MARK: - Step 7: Boundary Conditions & Red-Black Gauss-Seidel SOR Projection

    private mutating func enforceVelocityBoundaries(openBounds: Bool, closedFloor: Bool, parallel: Bool) {
        let nx = self.nx, ny = self.ny, nz = self.nz
        let ux = nx + 1, vy = ny + 1
        let strideZ = nx * ny
        let uStrideZ = ux * ny
        let vStrideZ = nx * vy
        solid.withUnsafeBufferPointer { sIn in
            u.withUnsafeMutableBufferPointer { uBuf in
                v.withUnsafeMutableBufferPointer { vBuf in
                    w.withUnsafeMutableBufferPointer { wBuf in
                        nonisolated(unsafe) let sp = sIn.baseAddress!
                        nonisolated(unsafe) let up = uBuf.baseAddress!
                        nonisolated(unsafe) let vp = vBuf.baseAddress!
                        nonisolated(unsafe) let wp = wBuf.baseAddress!
                        Self.parallelSlices(nz, parallel: parallel) { zRange in
                            for k in zRange {
                                let ck = k * strideZ
                                let uk = k * uStrideZ
                                let vk = k * vStrideZ
                                for j in 0..<ny {
                                    let cRow = ck + j * nx
                                    let uRow = uk + j * ux
                                    if !openBounds || sp[cRow] != 0 { up[uRow] = 0 }
                                    if !openBounds || sp[cRow + nx - 1] != 0 { up[uRow + nx] = 0 }
                                    for i in 1..<nx {
                                        if sp[cRow + i - 1] != 0 || sp[cRow + i] != 0 { up[uRow + i] = 0 }
                                    }
                                }
                                for i in 0..<nx {
                                    if closedFloor || sp[ck + i] != 0 { vp[vk + i] = 0 }
                                    if !openBounds || sp[ck + (ny - 1) * nx + i] != 0 { vp[vk + ny * nx + i] = 0 }
                                }
                                for j in 1..<ny {
                                    let bRow = ck + (j - 1) * nx
                                    let aRow = ck + j * nx
                                    let vRow = vk + j * nx
                                    for i in 0..<nx {
                                        if sp[bRow + i] != 0 || sp[aRow + i] != 0 { vp[vRow + i] = 0 }
                                    }
                                }
                                if k == 0 {
                                    for idx in 0..<strideZ {
                                        if !openBounds || sp[idx] != 0 { wp[idx] = 0 }
                                    }
                                } else {
                                    let prevK = (k - 1) * strideZ
                                    for idx in 0..<strideZ {
                                        if sp[prevK + idx] != 0 || sp[ck + idx] != 0 { wp[ck + idx] = 0 }
                                    }
                                }
                            }
                        }
                        if !openBounds {
                            let lastK = nz * strideZ
                            for idx in 0..<strideZ { wp[lastK + idx] = 0 }
                        } else {
                            let lastCellK = (nz - 1) * strideZ
                            let lastFaceK = nz * strideZ
                            for idx in 0..<strideZ {
                                if sp[lastCellK + idx] != 0 { wp[lastFaceK + idx] = 0 }
                            }
                        }
                    }
                }
            }
        }
    }

    private mutating func computeDivergence(invDx: Float, invDy: Float, invDz: Float, parallel: Bool) -> Float {
        let nx = self.nx, ny = self.ny, nz = self.nz
        let ux = nx + 1, vy = ny + 1
        let strideZ = nx * ny
        let uStrideZ = ux * ny
        let vStrideZ = nx * vy
        var sliceSumSq = [Double](repeating: 0, count: nz)
        var sliceCount = [Int](repeating: 0, count: nz)
        u.withUnsafeBufferPointer { uIn in
            v.withUnsafeBufferPointer { vIn in
                w.withUnsafeBufferPointer { wIn in
                    solid.withUnsafeBufferPointer { sIn in
                        divergence.withUnsafeMutableBufferPointer { divBuf in
                            sliceSumSq.withUnsafeMutableBufferPointer { sqBuf in
                                sliceCount.withUnsafeMutableBufferPointer { cntBuf in
                                    nonisolated(unsafe) let up = uIn.baseAddress!
                                    nonisolated(unsafe) let vp = vIn.baseAddress!
                                    nonisolated(unsafe) let wp = wIn.baseAddress!
                                    nonisolated(unsafe) let sp = sIn.baseAddress!
                                    nonisolated(unsafe) let dp = divBuf.baseAddress!
                                    nonisolated(unsafe) let sqp = sqBuf.baseAddress!
                                    nonisolated(unsafe) let cntp = cntBuf.baseAddress!
                                    Self.parallelSlices(nz, parallel: parallel) { zRange in
                                        for k in zRange {
                                            let ck = k * strideZ
                                            let uk = k * uStrideZ
                                            let vk = k * vStrideZ
                                            var sumSq = 0.0
                                            var cnt = 0
                                            for j in 0..<ny {
                                                let cRow = ck + j * nx
                                                let uRow = uk + j * ux
                                                let vRow = vk + j * nx
                                                for i in 0..<nx {
                                                    let idx = cRow + i
                                                    if sp[idx] != 0 {
                                                        dp[idx] = 0
                                                        continue
                                                    }
                                                    let du = (up[uRow + i + 1] - up[uRow + i]) * invDx
                                                    let dv = (vp[vRow + nx + i] - vp[vRow + i]) * invDy
                                                    let dw = (wp[idx + strideZ] - wp[idx]) * invDz
                                                    let d = du + dv + dw
                                                    dp[idx] = d
                                                    sumSq += Double(d) * Double(d)
                                                    cnt += 1
                                                }
                                            }
                                            sqp[k] = sumSq
                                            cntp[k] = cnt
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        var totalSq = 0.0
        var totalCnt = 0
        for k in 0..<nz {
            totalSq += sliceSumSq[k]
            totalCnt += sliceCount[k]
        }
        return totalCnt > 0 ? Float((totalSq / Double(totalCnt)).squareRoot()) : 0
    }

    // A dense pressure solve spends most of its time far outside a small plume.
    // Find the support of the right-hand side once on large grids only.
    private func pressureRegion() -> (x: Range<Int>, y: Range<Int>, z: Range<Int>) {
        guard cellCount > SmokeVolume.legacyMaximumCells else { return (0..<nx, 0..<ny, 0..<nz) }
        var x0 = nx, y0 = ny, z0 = nz
        var x1 = 0, y1 = 0, z1 = 0
        divergence.withUnsafeBufferPointer { values in
            for k in 0..<nz {
                for j in 0..<ny {
                    let row = (k * ny + j) * nx
                    for i in 0..<nx where values[row + i] != 0 {
                        x0 = min(x0, i); x1 = max(x1, i + 1)
                        y0 = min(y0, j); y1 = max(y1, j + 1)
                        z0 = min(z0, k); z1 = max(z1, k + 1)
                    }
                }
            }
        }
        guard x1 > 0 else { return (0..<0, 0..<0, 0..<0) }
        return (x0..<x1, y0..<y1, z0..<z1)
    }

    private mutating func projectPressure(
        iterations: Int, invDx: Float, invDy: Float, invDz: Float,
        openBounds: Bool, closedFloor: Bool, parallel: Bool
    ) {
        let nx = self.nx, ny = self.ny, nz = self.nz
        let ux = nx + 1, vy = ny + 1
        let strideZ = nx * ny
        let uStrideZ = ux * ny
        let vStrideZ = nx * vy
        let ax = invDx * invDx
        let ay = invDy * invDy
        let az = invDz * invDz
        let omega: Float = 1.45
        let oneMinusOmega: Float = 1.0 - omega

        // Clear pressure each tick for strict stability across topology changes.
        pressure.withUnsafeMutableBufferPointer { buf in
            buf.update(repeating: 0)
        }
        let region = pressureRegion()
        guard !region.x.isEmpty else { return }

        // Red-Black Gauss-Seidel SOR: each color writes only parity-matching cells
        // and reads only opposite-parity cells, so parallel Z-slices are race-free
        // and bit-identical across 1 vs N threads.
        divergence.withUnsafeBufferPointer { divIn in
            solid.withUnsafeBufferPointer { sIn in
                pressure.withUnsafeMutableBufferPointer { pBuf in
                    nonisolated(unsafe) let dp = divIn.baseAddress!
                    nonisolated(unsafe) let sp = sIn.baseAddress!
                    nonisolated(unsafe) let pp = pBuf.baseAddress!
                    for iteration in 0..<iterations {
                        for color in 0..<2 {
                            // Pressure starts at zero. Opposite-parity neighbors can
                            // propagate a nonzero value by at most one cell per color.
                            let reach = iteration * 2 + color
                            let x0 = max(0, region.x.lowerBound - reach)
                            let x1 = min(nx, region.x.upperBound + reach)
                            let y0 = max(0, region.y.lowerBound - reach)
                            let y1 = min(ny, region.y.upperBound + reach)
                            let z0 = max(0, region.z.lowerBound - reach)
                            let z1 = min(nz, region.z.upperBound + reach)
                            Self.parallelSlices(z1 - z0, parallel: parallel) { zRange in
                                for k in (zRange.lowerBound + z0)..<(zRange.upperBound + z0) {
                                    let ck = k * strideZ
                                    for j in y0..<y1 {
                                        let row = ck + j * nx
                                        var i = x0 + ((x0 + j + k + color) & 1)
                                        while i < x1 {
                                            let idx = row + i
                                            if sp[idx] == 0 {
                                                var sum: Float = -dp[idx]
                                                var diag: Float = 0
                                                if i > 0 {
                                                    if sp[idx - 1] == 0 { sum += ax * pp[idx - 1]; diag += ax }
                                                } else if openBounds {
                                                    diag += ax
                                                }
                                                if i + 1 < nx {
                                                    if sp[idx + 1] == 0 { sum += ax * pp[idx + 1]; diag += ax }
                                                } else if openBounds {
                                                    diag += ax
                                                }
                                                if j > 0 {
                                                    if sp[idx - nx] == 0 { sum += ay * pp[idx - nx]; diag += ay }
                                                } else if !closedFloor {
                                                    diag += ay
                                                }
                                                if j + 1 < ny {
                                                    if sp[idx + nx] == 0 { sum += ay * pp[idx + nx]; diag += ay }
                                                } else if openBounds {
                                                    diag += ay
                                                }
                                                if k > 0 {
                                                    if sp[idx - strideZ] == 0 { sum += az * pp[idx - strideZ]; diag += az }
                                                } else if openBounds {
                                                    diag += az
                                                }
                                                if k + 1 < nz {
                                                    if sp[idx + strideZ] == 0 { sum += az * pp[idx + strideZ]; diag += az }
                                                } else if openBounds {
                                                    diag += az
                                                }
                                                if diag > 0 {
                                                    let gs = sum / diag
                                                    pp[idx] = oneMinusOmega * pp[idx] + omega * gs
                                                }
                                            }
                                            i += 2
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // Subtract pressure gradient from staggered velocities.
        pressure.withUnsafeBufferPointer { pIn in
            solid.withUnsafeBufferPointer { sIn in
                u.withUnsafeMutableBufferPointer { uBuf in
                    v.withUnsafeMutableBufferPointer { vBuf in
                        w.withUnsafeMutableBufferPointer { wBuf in
                            nonisolated(unsafe) let pp = pIn.baseAddress!
                            nonisolated(unsafe) let sp = sIn.baseAddress!
                            nonisolated(unsafe) let up = uBuf.baseAddress!
                            nonisolated(unsafe) let vp = vBuf.baseAddress!
                            nonisolated(unsafe) let wp = wBuf.baseAddress!
                            Self.parallelSlices(nz, parallel: parallel) { zRange in
                                for k in zRange {
                                    let ck = k * strideZ
                                    let uk = k * uStrideZ
                                    let vk = k * vStrideZ
                                    for j in 0..<ny {
                                        let cRow = ck + j * nx
                                        let uRow = uk + j * ux
                                        if openBounds && sp[cRow] == 0 {
                                            up[uRow] = Self.clampSpeed(up[uRow] - pp[cRow] * invDx)
                                        }
                                        if openBounds && sp[cRow + nx - 1] == 0 {
                                            up[uRow + nx] = Self.clampSpeed(up[uRow + nx] + pp[cRow + nx - 1] * invDx)
                                        }
                                        for i in 1..<nx {
                                            if sp[cRow + i - 1] == 0 && sp[cRow + i] == 0 {
                                                let grad = (pp[cRow + i] - pp[cRow + i - 1]) * invDx
                                                up[uRow + i] = Self.clampSpeed(up[uRow + i] - grad)
                                            }
                                        }
                                    }
                                    for i in 0..<nx {
                                        if !closedFloor && sp[ck + i] == 0 {
                                            vp[vk + i] = Self.clampSpeed(vp[vk + i] - pp[ck + i] * invDy)
                                        }
                                        if openBounds && sp[ck + (ny - 1) * nx + i] == 0 {
                                            vp[vk + ny * nx + i] = Self.clampSpeed(vp[vk + ny * nx + i] + pp[ck + (ny - 1) * nx + i] * invDy)
                                        }
                                    }
                                    for j in 1..<ny {
                                        let bRow = ck + (j - 1) * nx
                                        let aRow = ck + j * nx
                                        let vRow = vk + j * nx
                                        for i in 0..<nx {
                                            if sp[bRow + i] == 0 && sp[aRow + i] == 0 {
                                                let grad = (pp[aRow + i] - pp[bRow + i]) * invDy
                                                vp[vRow + i] = Self.clampSpeed(vp[vRow + i] - grad)
                                            }
                                        }
                                    }
                                    if k == 0 {
                                        if openBounds {
                                            for idx in 0..<strideZ where sp[idx] == 0 {
                                                wp[idx] = Self.clampSpeed(wp[idx] - pp[idx] * invDz)
                                            }
                                        }
                                    } else {
                                        let prevK = (k - 1) * strideZ
                                        for idx in 0..<strideZ {
                                            if sp[prevK + idx] == 0 && sp[ck + idx] == 0 {
                                                let grad = (pp[ck + idx] - pp[prevK + idx]) * invDz
                                                wp[ck + idx] = Self.clampSpeed(wp[ck + idx] - grad)
                                            }
                                        }
                                    }
                                }
                            }
                            if openBounds {
                                let lastCellK = (nz - 1) * strideZ
                                let lastFaceK = nz * strideZ
                                for idx in 0..<strideZ where sp[lastCellK + idx] == 0 {
                                    wp[lastFaceK + idx] = Self.clampSpeed(wp[lastFaceK + idx] + pp[lastCellK + idx] * invDz)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Step 8: Decay

    private mutating func applyDecayAndCheckActive(
        dissolve: Float, cooling: Float, dt: Float, hasEmitters: Bool, parallel: Bool
    ) -> Bool {
        let nx = self.nx, ny = self.ny, nz = self.nz
        let strideZ = nx * ny
        let dDecay = dissolve > 0 ? expf(-dissolve * dt) : 1.0
        let tDecay = cooling > 0 ? expf(-cooling * dt) : 1.0
        var sliceActive = [UInt8](repeating: 0, count: nz)
        density.withUnsafeMutableBufferPointer { dBuf in
            temperature.withUnsafeMutableBufferPointer { tBuf in
                fuel.withUnsafeMutableBufferPointer { fBuf in
                    sliceActive.withUnsafeMutableBufferPointer { aBuf in
                        nonisolated(unsafe) let dp = dBuf.baseAddress!
                        nonisolated(unsafe) let tp = tBuf.baseAddress!
                        nonisolated(unsafe) let fp = fBuf.baseAddress!
                        nonisolated(unsafe) let ap = aBuf.baseAddress!
                        Self.parallelSlices(nz, parallel: parallel) { zRange in
                            for k in zRange {
                                let lo = k * strideZ
                                let hi = lo + strideZ
                                var active: UInt8 = 0
                                for idx in lo..<hi {
                                    var d = dp[idx] * dDecay
                                    if d < 1e-6 || !d.isFinite { d = 0 }
                                    var t = tp[idx] * tDecay
                                    if t < 1e-6 || !t.isFinite { t = 0 }
                                    var f = fp[idx]
                                    if f < 1e-6 || !f.isFinite { f = 0 }
                                    dp[idx] = d
                                    tp[idx] = t
                                    fp[idx] = f
                                    if d > 0 || t > 0 || f > 0 { active = 1 }
                                }
                                ap[k] = active
                            }
                        }
                    }
                }
            }
        }
        if hasEmitters { return true }
        for k in 0..<nz where sliceActive[k] != 0 { return true }
        return false
    }

    // MARK: - Packing, Sampling, Reporting

    mutating func packedStorage() -> RenderVolumeStorage {
        if let cachedPacked { return cachedPacked }
        guard hasActiveContent else {
            cachedPacked = .empty
            return .empty
        }
        let count = cellCount
        let data = [UInt16](unsafeUninitializedCapacity: count * 2) { buf, outCount in
            density.withUnsafeBufferPointer { dIn in
                temperature.withUnsafeBufferPointer { tIn in
                    nonisolated(unsafe) let dp = dIn.baseAddress!
                    nonisolated(unsafe) let tp = tIn.baseAddress!
                    nonisolated(unsafe) let op = buf.baseAddress!
                    let strideZ = nx * ny
                    Self.parallelSlices(nz, parallel: true) { zRange in
                        for k in zRange {
                            let lo = k * strideZ
                            let hi = lo + strideZ
                            for idx in lo..<hi {
                                op[idx * 2] = VolumeHalf.pack(dp[idx])
                                op[idx * 2 + 1] = VolumeHalf.pack(tp[idx])
                            }
                        }
                    }
                }
            }
            outCount = count * 2
        }
        let support = cellCount >= 32 * 32 * 32 ? (scalarBricks ?? SmokeBricks(self)) : nil
        let storage = RenderVolumeStorage(gridNX: nx, gridNY: ny, gridNZ: nz, data: data, bricks: support)
        cachedPacked = storage
        return storage
    }

    func sampleLocal(uvw: V3, openBounds: Bool, closedFloor: Bool) -> (density: Float, temperature: Float, fuel: Float, velocity: V3) {
        if uvw.x < 0 || uvw.x > 1 || uvw.y < 0 || uvw.y > 1 || uvw.z < 0 || uvw.z > 1 {
            return (0, 0, 0, .zero)
        }
        let px = uvw.x * Float(nx)
        let py = uvw.y * Float(ny)
        let pz = uvw.z * Float(nz)
        let d = density.withUnsafeBufferPointer { dp in
            solid.withUnsafeBufferPointer { sp in
                Self.sampleCellScalar(dp.baseAddress!, sp.baseAddress!, nx: nx, ny: ny, nz: nz,
                                      px, py, pz, openBounds: openBounds, closedFloor: closedFloor).value
            }
        }
        let t = temperature.withUnsafeBufferPointer { tp in
            solid.withUnsafeBufferPointer { sp in
                Self.sampleCellScalar(tp.baseAddress!, sp.baseAddress!, nx: nx, ny: ny, nz: nz,
                                      px, py, pz, openBounds: openBounds, closedFloor: closedFloor).value
            }
        }
        let f = fuel.withUnsafeBufferPointer { fp in
            solid.withUnsafeBufferPointer { sp in
                Self.sampleCellScalar(fp.baseAddress!, sp.baseAddress!, nx: nx, ny: ny, nz: nz,
                                      px, py, pz, openBounds: openBounds, closedFloor: closedFloor).value
            }
        }
        let vx = u.withUnsafeBufferPointer { up in
            Self.sampleStaggered(up.baseAddress!, sx: nx + 1, sy: ny, sz: nz, px, py - 0.5, pz - 0.5)
        }
        let vyVal = v.withUnsafeBufferPointer { vp in
            Self.sampleStaggered(vp.baseAddress!, sx: nx, sy: ny + 1, sz: nz, px - 0.5, py, pz - 0.5)
        }
        let vzVal = w.withUnsafeBufferPointer { wp in
            Self.sampleStaggered(wp.baseAddress!, sx: nx, sy: ny, sz: nz + 1, px - 0.5, py - 0.5, pz)
        }
        return (d, t, f, V3(vx, vyVal, vzVal))
    }

    func report(name: String, scale: V3) -> SmokeVolumeReport {
        let sx = max(Double(1e-4), abs(Double(scale.x)))
        let sy = max(Double(1e-4), abs(Double(scale.y)))
        let sz = max(Double(1e-4), abs(Double(scale.z)))
        let cellVol = (sx * sy * sz) / Double(cellCount)
        let ux = nx + 1, vy = ny + 1
        let strideZ = nx * ny
        let uStrideZ = ux * ny
        let vStrideZ = nx * vy
        var totalD = 0.0
        var totalF = 0.0
        var maxD: Float = 0
        var maxT: Float = 0
        var maxSpeedSq: Float = 0
        var active = 0
        var solids = 0
        for k in 0..<nz {
            let ck = k * strideZ
            let uk = k * uStrideZ
            let vk = k * vStrideZ
            for j in 0..<ny {
                let cRow = ck + j * nx
                let uRow = uk + j * ux
                let vRow = vk + j * nx
                for i in 0..<nx {
                    let idx = cRow + i
                    if solid[idx] != 0 {
                        solids += 1
                        continue
                    }
                    let d = density[idx]
                    let t = temperature[idx]
                    let f = fuel[idx]
                    totalD += Double(d)
                    totalF += Double(f)
                    if d > maxD { maxD = d }
                    if t > maxT { maxT = t }
                    if d > 1e-4 || t > 1e-4 || f > 1e-4 { active += 1 }
                    let vx = 0.5 * (u[uRow + i] + u[uRow + i + 1])
                    let vyVal = 0.5 * (v[vRow + i] + v[vRow + nx + i])
                    let vzVal = 0.5 * (w[idx] + w[idx + strideZ])
                    let s2 = vx * vx + vyVal * vyVal + vzVal * vzVal
                    if s2 > maxSpeedSq { maxSpeedSq = s2 }
                }
            }
        }
        return SmokeVolumeReport(
            name: name,
            resolution: [nx, ny, nz],
            totalDensity: totalD,
            totalMass: totalD * cellVol,
            totalFuel: totalF,
            maxDensity: maxD,
            maxTemperature: maxT,
            maxSpeed: maxSpeedSq.squareRoot(),
            activeCellCount: active,
            solidCellCount: solids,
            stepTick: stepTick,
            preProjectionRMSDivergence: preProjectionRMSDivergence,
            postProjectionRMSDivergence: postProjectionRMSDivergence, scalarWork: transportReport
        )
    }

    /// World-space density center of mass (used by simulation checks and tests).
    func densityCenterOfMass(domainPosition: D3, basis: Basis, scale: V3) -> D3? {
        let sx = Double(scale.x), sy = Double(scale.y), sz = Double(scale.z)
        let invNx = 1.0 / Double(nx), invNy = 1.0 / Double(ny), invNz = 1.0 / Double(nz)
        let strideZ = nx * ny
        var sumW = 0.0
        var sumX = 0.0, sumY = 0.0, sumZ = 0.0
        for k in 0..<nz {
            let lz = ((Double(k) + 0.5) * invNz - 0.5) * sz
            let ck = k * strideZ
            for j in 0..<ny {
                let ly = ((Double(j) + 0.5) * invNy - 0.5) * sy
                let row = ck + j * nx
                for i in 0..<nx {
                    let w = Double(density[row + i])
                    guard w > 0 else { continue }
                    let lx = ((Double(i) + 0.5) * invNx - 0.5) * sx
                    sumW += w
                    sumX += w * lx
                    sumY += w * ly
                    sumZ += w * lz
                }
            }
        }
        guard sumW > 0 else { return nil }
        let local = D3(sumX / sumW, sumY / sumW, sumZ / sumW)
        return domainPosition + basis.rotate(local)
    }
}
