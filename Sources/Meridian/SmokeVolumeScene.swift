import Foundation

extension Game {
    var orderedSmokeVolumes: [String] {
        if let smokeIDs { return smokeIDs }
        let ids = orderedIDs.filter { entities[$0]?.smokeVolume != nil }
        smokeIDs = ids
        return ids
    }

    var orderedSmokeEmitters: [String] {
        if let smokeEmitterIDs { return smokeEmitterIDs }
        let ids = orderedIDs.filter { entities[$0]?.smokeEmitter != nil }
        smokeEmitterIDs = ids
        return ids
    }

    func refreshSmoke(_ entity: Entity, replacing old: Entity?) {
        if old?.smokeVolume != entity.smokeVolume {
            if old?.smokeVolume == nil && entity.smokeVolume != nil { smokeVolumeCount += 1 }
            if old?.smokeVolume != nil && entity.smokeVolume == nil { smokeVolumeCount -= 1 }
            smokeIDs = nil
            if let next = entity.smokeVolume, let existing = smokeStates[entity.id],
               existing.nx == next.nx && existing.ny == next.ny && existing.nz == next.nz {
                // Keep live grid when only shading or simulation parameters changed.
            } else {
                smokeStates[entity.id] = nil
            }
        }
        if (old?.smokeEmitter != nil) != (entity.smokeEmitter != nil) {
            smokeEmitterIDs = nil
        }
    }

    /// Clear transient voxel buffers for a single `SmokeVolume` entity.
    public func resetSmokeVolume(_ id: String) {
        smokeStates[id] = nil
    }

    /// Clear transient voxel buffers for all `SmokeVolume` entities.
    public func resetAllSmokeVolumes() {
        smokeStates.removeAll(keepingCapacity: true)
    }

    func advanceSmokeVolumes(parallel: Bool = true) {
        guard smokeVolumeCount > 0 else { return }
        let volumeIDs = orderedSmokeVolumes
        guard !volumeIDs.isEmpty else { return }
        let emitterIDs = orderedSmokeEmitters
        let fields = forceFieldCount > 0 ? activeForceFields(forRigid: false, forDeformable: false) : []
        let now = Double(tick - 1) * Self.timeStep
        let dt = Float(Self.timeStep)
        let groundSampler: SmokeTerrainSampler?
        if let terrain {
            nonisolated(unsafe) let t = terrain
            groundSampler = SmokeTerrainSampler { x, z in t.height(x: x, z: z) }
        } else {
            groundSampler = nil
        }

        // Collect all solid obstacles once in deterministic sorted entity ID order.
        var allObstacles: [(id: String, obstacle: SmokeObstacle)] = []
        if !colliders.isEmpty {
            allObstacles.reserveCapacity(colliders.count)
            for key in colliders {
                guard let raw = entities[key], raw.smokeVolume == nil,
                      let world = presentedEntity(key) ?? worldEntity(key),
                      let obs = SmokeObstacle(entity: world) else { continue }
                allObstacles.append((key, obs))
            }
        }

        for id in volumeIDs {
            guard let world = presentedEntity(id) ?? worldEntity(id),
                  let settings = world.smokeVolume, settings.isEnabled else { continue }
            let basis = Basis(world)
            let s = D3(world.scale)
            let hx = abs(s.x) * 0.5, hy = abs(s.y) * 0.5, hz = abs(s.z) * 0.5
            let ex = abs(basis.x.x) * hx + abs(basis.y.x) * hy + abs(basis.z.x) * hz
            let ey = abs(basis.x.y) * hx + abs(basis.y.y) * hy + abs(basis.z.y) * hz
            let ez = abs(basis.x.z) * hx + abs(basis.y.z) * hy + abs(basis.z.z) * hz
            let domMin = world.position - D3(ex, ey, ez)
            let domMax = world.position + D3(ex, ey, ez)

            var emitters: [EvaluatedSmokeEmitter] = []
            for eid in emitterIDs {
                guard let ew = presentedEntity(eid) ?? worldEntity(eid),
                      let emitter = ew.smokeEmitter,
                      let eval = EvaluatedSmokeEmitter(id: eid, emitter: emitter, entity: ew, domainBasis: basis)
                else { continue }
                if eval.maxWorld.x < domMin.x || eval.minWorld.x > domMax.x ||
                   eval.maxWorld.y < domMin.y || eval.minWorld.y > domMax.y ||
                   eval.maxWorld.z < domMin.z || eval.minWorld.z > domMax.z {
                    continue
                }
                emitters.append(eval)
            }

            // Skip allocating a grid if there are no emitters and no existing live state.
            if emitters.isEmpty && smokeStates[id] == nil { continue }

            var obstacles: [SmokeObstacle] = []
            for item in allObstacles where item.id != id {
                let o = item.obstacle
                if o.maxWorld.x < domMin.x || o.minWorld.x > domMax.x ||
                   o.maxWorld.y < domMin.y || o.minWorld.y > domMax.y ||
                   o.maxWorld.z < domMin.z || o.minWorld.z > domMax.z {
                    continue
                }
                obstacles.append(o)
            }

            // Move the grid out before mutating it. Retaining a second reference
            // here forces Swift to copy every touched array on each debug tick.
            var state = smokeStates.removeValue(forKey: id) ?? SmokeGridState(nx: settings.nx, ny: settings.ny, nz: settings.nz)
            if state.nx != settings.nx || state.ny != settings.ny || state.nz != settings.nz {
                state = SmokeGridState(nx: settings.nx, ny: settings.ny, nz: settings.nz)
            }
            state.step(
                settings: settings,
                domainPosition: world.position,
                domainBasisX: basis.x,
                domainBasisY: basis.y,
                domainBasisZ: basis.z,
                domainScale: world.scale,
                emitters: emitters,
                obstacles: obstacles,
                forceFields: fields,
                terrain: groundSampler,
                dt: dt,
                time: now,
                parallel: parallel && !smokeForceSingleThreaded
            )
            // Retain velocity and tick for a later restart. Once the last
            // plume dies, the large projection and transport scratch can go.
            smokeStates[id] = state.hasActiveContent ? state : state.checkpointState()
        }
    }

    func buildRenderVolumes(eye: D3, collectionFilter: CollectionVisibilityFilter? = nil) -> [RenderVolume] {
        guard smokeVolumeCount > 0 else { return [] }
        let ids = orderedSmokeVolumes
        guard !ids.isEmpty else { return [] }
        var result: [RenderVolume] = []
        result.reserveCapacity(min(ids.count, SmokeVolume.maximumActiveVolumes))
        for id in ids {
            guard result.count < SmokeVolume.maximumActiveVolumes else { break }
            guard collectionFilter?.isHidden(id) != true,
                  let world = presentedEntity(id) ?? worldEntity(id),
                  world.hidden != true,
                  let settings = world.smokeVolume, settings.isEnabled else { continue }
            let ambient = settings.resolvedAmbientDensity
            let hasGrid = smokeStates[id]?.hasActiveContent == true
            guard hasGrid || ambient > 0 else { continue }

            let storage: RenderVolumeStorage
            let revision: UInt64
            if hasGrid, var state = smokeStates[id] {
                smokeStates[id] = nil
                storage = state.packedStorage()
                revision = state.revision
                smokeStates[id] = state
            } else {
                storage = .empty
                revision = 0
            }

            let sx = max(Double(1e-4), abs(Double(world.scale.x)))
            let sy = max(Double(1e-4), abs(Double(world.scale.y)))
            let sz = max(Double(1e-4), abs(Double(world.scale.z)))
            let basis = Basis(world)
            let rel = world.position - eye
            let invX = 1.0 / sx, invY = 1.0 / sy, invZ = 1.0 / sz
            let r0x = Float(basis.x.x * invX), r0y = Float(basis.x.y * invX), r0z = Float(basis.x.z * invX)
            let r1x = Float(basis.y.x * invY), r1y = Float(basis.y.y * invY), r1z = Float(basis.y.z * invY)
            let r2x = Float(basis.z.x * invZ), r2y = Float(basis.z.y * invZ), r2z = Float(basis.z.z * invZ)
            let dotX = basis.x.x * rel.x + basis.x.y * rel.y + basis.x.z * rel.z
            let dotY = basis.y.x * rel.x + basis.y.y * rel.y + basis.y.z * rel.z
            let dotZ = basis.z.x * rel.x + basis.z.y * rel.y + basis.z.z * rel.z
            let w0 = Float(0.5 - dotX * invX)
            let w1 = Float(0.5 - dotY * invY)
            let w2 = Float(0.5 - dotZ * invZ)
            let worldToLocal = VolumeMatrix(
                r0: V4(r0x, r0y, r0z, w0),
                r1: V4(r1x, r1y, r1z, w1),
                r2: V4(r2x, r2y, r2z, w2),
                r3: V4(0, 0, 0, 1)
            )
            let corner = rel - basis.x * (sx * 0.5) - basis.y * (sy * 0.5) - basis.z * (sz * 0.5)
            let localToWorld = VolumeMatrix(
                r0: V4(Float(basis.x.x * sx), Float(basis.y.x * sy), Float(basis.z.x * sz), Float(corner.x)),
                r1: V4(Float(basis.x.y * sx), Float(basis.y.y * sy), Float(basis.z.y * sz), Float(corner.y)),
                r2: V4(Float(basis.x.z * sx), Float(basis.y.z * sy), Float(basis.z.z * sz), Float(corner.z)),
                r3: V4(0, 0, 0, 1)
            )

            result.append(RenderVolume(
                id: id,
                worldToLocal: worldToLocal,
                localToWorld: localToWorld,
                nx: settings.nx, ny: settings.ny, nz: settings.nz,
                color: settings.color,
                densityScale: settings.densityScale,
                anisotropy: settings.anisotropy,
                emissionStrength: settings.emissionStrength,
                blackbodyTint: settings.resolvedBlackbodyTint,
                minKelvin: settings.resolvedMinKelvin,
                maxKelvin: settings.resolvedMaxKelvin,
                stepSize: settings.resolvedStepSize,
                ambientDensity: ambient,
                noiseAmount: settings.resolvedNoiseAmount,
                noiseScale: settings.resolvedNoiseScale,
                revision: revision,
                storage: storage
            ))
        }
        return result
    }

    /// Last transport pass without reducing the whole grid for the inspector.
    public func smokeBrickReport(_ id: String) -> SmokeBrickReport? {
        smokeStates[id]?.transportReport
    }

    /// Return diagnostic statistics for a named `SmokeVolume` entity.
    public func smokeReport(_ id: String) throws -> SmokeVolumeReport {
        guard let raw = entities[id] else {
            throw SceneError.invalidEntity(id, reason: "does not exist")
        }
        guard let world = presentedEntity(id) ?? worldEntity(id),
              let settings = world.smokeVolume ?? raw.smokeVolume else {
            throw SceneError.invalidEntity(id, reason: "does not have a smokeVolume")
        }
        if let state = smokeStates[id] {
            return state.report(name: id, scale: world.scale)
        }
        return SmokeVolumeReport(
            name: id,
            resolution: settings.resolution,
            totalDensity: 0,
            totalMass: 0,
            totalFuel: 0,
            maxDensity: 0,
            maxTemperature: 0,
            maxSpeed: 0,
            activeCellCount: 0,
            solidCellCount: 0,
            stepTick: 0,
            preProjectionRMSDivergence: 0,
            postProjectionRMSDivergence: 0
        )
    }

    /// Sample trilinear `(density, temperature, fuel, velocity)` at one world-space point
    /// from a named `SmokeVolume` entity (or summed across all active smoke domains when `entity` is `nil`).
    public func smokeSample(at point: D3, entity id: String? = nil) throws -> SmokeVolumeSample {
        guard point.inWorld else {
            throw SceneError.invalidEntity(id ?? "smokeVolume", reason: "sample point must be finite and within 1e13 m")
        }
        let targets: [String]
        if let id {
            guard entities[id] != nil else {
                throw SceneError.invalidEntity(id, reason: "does not exist")
            }
            guard entities[id]?.smokeVolume != nil else {
                throw SceneError.invalidEntity(id, reason: "does not have a smokeVolume")
            }
            targets = [id]
        } else {
            targets = orderedSmokeVolumes
        }
        var totalD: Float = 0
        var totalT: Float = 0
        var totalF: Float = 0
        var totalV = V3.zero
        for tid in targets {
            guard let world = presentedEntity(tid) ?? worldEntity(tid),
                  let settings = world.smokeVolume, settings.isEnabled else { continue }
            let basis = Basis(world)
            let sx = max(Double(1e-4), abs(Double(world.scale.x)))
            let sy = max(Double(1e-4), abs(Double(world.scale.y)))
            let sz = max(Double(1e-4), abs(Double(world.scale.z)))
            let rel = point - world.position
            let u = Float((rel.x * basis.x.x + rel.y * basis.x.y + rel.z * basis.x.z) / sx + 0.5)
            let v = Float((rel.x * basis.y.x + rel.y * basis.y.y + rel.z * basis.y.z) / sy + 0.5)
            let w = Float((rel.x * basis.z.x + rel.y * basis.z.y + rel.z * basis.z.z) / sz + 0.5)
            guard u >= 0 && u <= 1 && v >= 0 && v <= 1 && w >= 0 && w <= 1 else { continue }
            let uvw = V3(u, v, w)
            if let state = smokeStates[tid], state.hasActiveContent {
                let s = state.sampleLocal(uvw: uvw, openBounds: settings.openBounds, closedFloor: settings.hasClosedFloor)
                totalD += s.density
                totalT += s.temperature
                totalF += s.fuel
                let wv = basis.rotate(D3(s.velocity))
                totalV += V3(Float(wv.x), Float(wv.y), Float(wv.z))
            }
            let ambient = settings.resolvedAmbientDensity
            if ambient > 0 {
                let amt = settings.resolvedNoiseAmount
                if amt > 0 {
                    let ns = settings.resolvedNoiseScale
                    let n = SmokeNoise.fbm3D(u * ns, v * ns, w * ns)
                    totalD += ambient * ((1 - amt) + amt * n)
                } else {
                    totalD += ambient
                }
            }
        }
        return SmokeVolumeSample(point: point, density: totalD, temperature: totalT, fuel: totalF, velocity: totalV)
    }

    /// World-space density center of mass for a named domain (used in tests).
    func smokeDensityCenterOfMass(_ id: String) -> D3? {
        guard let world = presentedEntity(id) ?? worldEntity(id),
              let state = smokeStates[id] else { return nil }
        return state.densityCenterOfMass(domainPosition: world.position, basis: Basis(world), scale: world.scale)
    }
}
