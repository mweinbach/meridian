import Foundation

/// Pre-resolved `SmokeVolume` snapshot for deterministic aerodynamic drag sampling.
struct EvaluatedSmokeDragVolume: Sendable {
    let position: D3
    let basis: Basis
    let invScale: D3
    let minWorld: D3
    let maxWorld: D3
    let dragStrength: Double
    let openBounds: Bool
    let closedFloor: Bool
    let ambientDensity: Float
    let noiseAmount: Float
    let noiseScale: Float
    let state: SmokeGridState?

    @inline(__always)
    func sample(at point: D3) -> (density: Double, velocity: D3)? {
        if point.x < minWorld.x || point.x > maxWorld.x ||
           point.y < minWorld.y || point.y > maxWorld.y ||
           point.z < minWorld.z || point.z > maxWorld.z {
            return nil
        }
        let rel = point - position
        let u = (rel.x * basis.x.x + rel.y * basis.x.y + rel.z * basis.x.z) * invScale.x + 0.5
        let v = (rel.x * basis.y.x + rel.y * basis.y.y + rel.z * basis.y.z) * invScale.y + 0.5
        let w = (rel.x * basis.z.x + rel.y * basis.z.y + rel.z * basis.z.z) * invScale.z + 0.5
        guard u >= 0 && u <= 1 && v >= 0 && v <= 1 && w >= 0 && w <= 1 else { return nil }
        let uf = Float(u), vf = Float(v), wf = Float(w)
        var dens: Float = 0
        var vel = D3.zero
        if let state {
            // Ambient fog still couples to the local MAC velocity everywhere.
            // Otherwise an empty trilinear donor neighborhood has zero drag.
            if ambientDensity == 0, let map = state.scalarBricks {
                let i = max(0, min(state.nx - 2, Int(uf * Float(state.nx) - 0.5)))
                let j = max(0, min(state.ny - 2, Int(vf * Float(state.ny) - 0.5)))
                let k = max(0, min(state.nz - 2, Int(wf * Float(state.nz) - 0.5)))
                let first = map.index(i, j, k)
                if first == map.index(i + 1, j + 1, k + 1), !map.occupied[first] { return nil }
            }
            let s = state.sampleLocal(uvw: V3(uf, vf, wf), openBounds: openBounds, closedFloor: closedFloor)
            if s.density.isFinite && s.density > 0 { dens = s.density }
            let lv = s.velocity
            if lv.x.isFinite && lv.y.isFinite && lv.z.isFinite {
                vel = basis.rotate(D3(lv))
            }
        }
        if ambientDensity > 0 {
            if noiseAmount > 0 {
                let n = SmokeNoise.fbm3D(uf * noiseScale, vf * noiseScale, wf * noiseScale)
                dens += ambientDensity * ((1.0 - noiseAmount) + noiseAmount * n)
            } else {
                dens += ambientDensity
            }
        }
        guard dens > 0 else { return nil }
        return (Double(dens), vel)
    }
}

enum SmokeDrag {
    static let wakeAccelerationThreshold: Double = 1e-4

    /// Compute clamped drag velocity change `dv` over `dt` (seconds) matching `ForceField`'s
    /// `1 / dt` drag-rate cap so no body or particle can overshoot local smoke velocity in one step.
    static func velocityDelta(
        volumes: [EvaluatedSmokeDragVolume],
        at point: D3,
        velocity: D3,
        dt: Double
    ) -> (delta: D3, accelerationNorm: Double) {
        guard !volumes.isEmpty && dt > 0 && dt.isFinite else { return (.zero, 0) }
        var totalRate = 0.0
        var weightedVel = D3.zero
        for vol in volumes {
            guard let s = vol.sample(at: point) else { continue }
            let rate = vol.dragStrength * s.density
            guard rate > 0 && rate.isFinite else { continue }
            totalRate += rate
            weightedVel += s.velocity * rate
        }
        guard totalRate > 0 else { return (.zero, 0) }
        let target = weightedVel / totalRate
        let relative = target - velocity
        let clampedRate = min(totalRate, 1.0 / dt)
        let accel = relative * clampedRate
        guard accel.x.isFinite && accel.y.isFinite && accel.z.isFinite else { return (.zero, 0) }
        let norm = accel.norm
        return (accel * dt, norm)
    }
}

extension Game {
    /// Collect enabled `SmokeVolume` domains with `dragStrength > 0` in deterministic sorted ID order.
    func activeSmokeDragVolumes() -> [EvaluatedSmokeDragVolume] {
        guard smokeVolumeCount > 0 else { return [] }
        var result: [EvaluatedSmokeDragVolume] = []
        for id in orderedSmokeVolumes {
            guard let raw = entities[id], let rawVol = raw.smokeVolume,
                  rawVol.isEnabled, rawVol.resolvedDragStrength > 0 else { continue }
            let state = smokeStates[id]
            let hasGrid = state?.hasActiveContent == true
            let ambient = rawVol.resolvedAmbientDensity
            guard hasGrid || ambient > 0 else { continue }
            guard let world = presentedEntity(id) ?? worldEntity(id) else { continue }
            let sx = max(1e-4, abs(Double(world.scale.x)))
            let sy = max(1e-4, abs(Double(world.scale.y)))
            let sz = max(1e-4, abs(Double(world.scale.z)))
            let basis = Basis(world)
            let hx = sx * 0.5, hy = sy * 0.5, hz = sz * 0.5
            let ex = abs(basis.x.x) * hx + abs(basis.y.x) * hy + abs(basis.z.x) * hz
            let ey = abs(basis.x.y) * hx + abs(basis.y.y) * hy + abs(basis.z.y) * hz
            let ez = abs(basis.x.z) * hx + abs(basis.y.z) * hy + abs(basis.z.z) * hz
            let ext = D3(ex, ey, ez)
            result.append(EvaluatedSmokeDragVolume(
                position: world.position,
                basis: basis,
                invScale: D3(1.0 / sx, 1.0 / sy, 1.0 / sz),
                minWorld: world.position - ext,
                maxWorld: world.position + ext,
                dragStrength: Double(rawVol.resolvedDragStrength),
                openBounds: rawVol.openBounds,
                closedFloor: rawVol.hasClosedFloor,
                ambientDensity: ambient,
                noiseAmount: rawVol.resolvedNoiseAmount,
                noiseScale: rawVol.resolvedNoiseScale,
                state: hasGrid ? state : nil
            ))
        }
        return result
    }

    /// Apply smoke aerodynamic drag to dynamic rigid bodies before `Physics.step`.
    /// Sleeping islands are woken only when a non-zero plume applies acceleration above threshold.
    func applySmokeDragToRigidBodies(ids: [String]) {
        let volumes = activeSmokeDragVolumes()
        guard !volumes.isEmpty else { return }
        let dt = Self.timeStep
        var wokeAny = false
        for id in ids {
            guard let entity = entities[id], entity.body?.kind == .dynamic else { continue }
            let (dv, norm) = SmokeDrag.velocityDelta(volumes: volumes, at: entity.position, velocity: entity.velocity, dt: dt)
            guard norm > 0 else { continue }
            let sleeping = physicsRest.sleeping(id)
            if sleeping {
                guard norm > SmokeDrag.wakeAccelerationThreshold else { continue }
                wokeAny = true
            } else if norm > SmokeDrag.wakeAccelerationThreshold {
                wokeAny = true
            }
            let next = entity.velocity + dv
            if next.inWorld {
                setMotion(id, velocity: next, angular: entity.body?.angularVelocity)
            }
        }
        if wokeAny { physicsSleeping = false }
    }

    /// Apply smoke aerodynamic drag to a deformable's particle velocities.
    /// When `sleeping` is `true`, velocities are updated (and `true` is returned) only if at least
    /// one particle experiences acceleration above `SmokeDrag.wakeAccelerationThreshold`.
    @discardableResult
    static func applySmokeDrag(
        to state: inout DeformableState,
        volumes: [EvaluatedSmokeDragVolume],
        sleeping: Bool
    ) -> Bool {
        guard !volumes.isEmpty else { return false }
        let dt = Self.timeStep
        if sleeping {
            var shouldWake = false
            for i in state.points.indices {
                let (_, norm) = SmokeDrag.velocityDelta(volumes: volumes, at: state.points[i], velocity: state.velocities[i], dt: dt)
                if norm > SmokeDrag.wakeAccelerationThreshold {
                    shouldWake = true
                    break
                }
            }
            guard shouldWake else { return false }
        }
        var applied = false
        for i in state.points.indices {
            let (dv, norm) = SmokeDrag.velocityDelta(volumes: volumes, at: state.points[i], velocity: state.velocities[i], dt: dt)
            guard norm > 0 else { continue }
            let next = state.velocities[i] + dv
            if next.inWorld {
                state.velocities[i] = next
                applied = true
            }
        }
        return applied
    }
}
