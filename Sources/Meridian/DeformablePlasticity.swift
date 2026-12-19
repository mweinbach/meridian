import Foundation

/// Permanent (plastic) yielding for cloth and soft bodies. Once strain exceeds
/// `plasticYield`, a smooth tick-normalized share `plasticRate` of the excess
/// strain is absorbed into the rest lengths (and, for soft bodies, the rest
/// shape and volume), clamped within `plasticLimit` of the undeformed rest.
extension DeformableSolver {
    static func softRestMetrics(rest: [D3], inverseMass: [Double], triangles: [Int32]) -> (center: D3, volume: Double) {
        var center = D3.zero, total = 0.0
        for i in rest.indices {
            let m = 1.0 / inverseMass[i]
            center += rest[i] * m
            total += m
        }
        if total > 0 { center /= total }
        var sixfold = 0.0
        if let first = triangles.first {
            let origin = rest[Int(first)]
            for k in stride(from: 0, to: triangles.count, by: 3) {
                let pa = rest[Int(triangles[k])] - origin
                let pb = rest[Int(triangles[k + 1])] - origin
                let pc = rest[Int(triangles[k + 2])] - origin
                sixfold += (pa * pb.crossed(with: pc)).sum()
            }
        }
        return (center, sixfold / 6.0)
    }

    mutating func applyPlasticity(steps: Int) {
        guard let yield = settings.plasticYield, rig.kind != .rope else { return }
        let rate = settings.resolvedPlasticRate
        let limit = settings.resolvedPlasticLimit
        guard rate > 0, limit > 0 else { return }
        let fraction = rate >= 1 ? 1.0 : 1.0 - pow(1.0 - rate, 1.0 / Double(steps))
        guard fraction > 0 else { return }
        let minScale = max(0.1, 1.0 - limit)
        let maxScale = 1.0 + limit
        let origStretch = topology?.stretch ?? rig.stretch
        var changed = false

        for k in stretch.indices {
            let orig = origStretch[k].rest
            let cur = stretch[k].rest
            guard orig > 1e-12, cur > 1e-12 else { continue }
            let length = (x[Int(stretch[k].a)] - x[Int(stretch[k].b)]).norm
            let strain = (length - cur) / cur
            if abs(strain) > yield {
                let excess = strain > 0 ? (strain - yield) : (strain + yield)
                let target = cur * (1.0 + excess)
                let moved = cur + (target - cur) * fraction
                let clamped = min(maxScale * orig, max(minScale * orig, moved))
                if clamped != cur {
                    stretch[k].rest = clamped
                    changed = true
                }
            }
        }

        let origBend = topology?.bend ?? rig.bend
        for k in bend.indices {
            let orig = origBend[k].rest
            let cur = bend[k].rest
            guard orig > 1e-12, cur > 1e-12 else { continue }
            let length = (x[Int(bend[k].a)] - x[Int(bend[k].b)]).norm
            let strain = (length - cur) / cur
            if abs(strain) > yield {
                let excess = strain > 0 ? (strain - yield) : (strain + yield)
                let target = cur * (1.0 + excess)
                let moved = cur + (target - cur) * fraction
                let clamped = min(maxScale * orig, max(minScale * orig, moved))
                if clamped != cur {
                    bend[k].rest = clamped
                    changed = true
                }
            }
        }

        if rig.kind == .soft {
            let shapeChanged = yieldSoftShape(yield: yield, fraction: fraction, limit: limit, minScale: minScale)
            if shapeChanged { changed = true }
        }

        if changed {
            plasticActive = true
            plasticChanged = true
        }
    }

    private mutating func yieldSoftShape(yield: Double, fraction: Double, limit: Double, minScale: Double) -> Bool {
        let n = rig.count
        let activeRest = plasticRest ?? rig.rest
        let activeCenter = plasticRestCenter ?? rig.center
        var center = D3.zero, total = 0.0
        for i in 0..<n {
            let m = 1.0 / rig.inverseMass[i]
            center += x[i] * m
            total += m
        }
        guard total > 0 else { return false }
        center /= total
        var cx = D3.zero, cy = D3.zero, cz = D3.zero
        for i in 0..<n {
            let q = activeRest[i] - activeCenter
            let p = (x[i] - center) / rig.inverseMass[i]
            cx += p * q.x
            cy += p * q.y
            cz += p * q.z
        }
        let turn = Self.rotation(cx, cy, cz)
        var nextRest = activeRest
        var mutated = false
        let origCenter = rig.center
        let spacing = max(rig.spacing, 1e-6)
        for i in 0..<n {
            let rel = x[i] - center
            // Project world displacement back into the rest frame via Rᵀ.
            let localOffset = D3((turn.0 * rel).sum(), (turn.1 * rel).sum(), (turn.2 * rel).sum())
            let local = activeCenter + localOffset
            let delta = local - activeRest[i]
            let disp = delta.norm
            let radial = rig.rest[i] - origCenter
            let r0 = radial.norm
            let refDist = max(r0, spacing)
            let strain = disp / refDist
            guard strain > yield, disp > 1e-12 else { continue }
            let excess = disp - yield * refDist
            var candidate = activeRest[i] + delta * ((excess * fraction) / disp)
            // Clamp total drift from the undeformed rest shape.
            let fromOrig = candidate - rig.rest[i]
            let drift = fromOrig.norm
            let maxDrift = limit * refDist
            if drift > maxDrift, drift > 1e-12 {
                candidate = rig.rest[i] + fromOrig * (maxDrift / drift)
            }
            // Prevent inward inversion past the centre of the rest shape.
            if r0 > 1e-6 {
                let dir0 = radial / r0
                let fromCenter = candidate - origCenter
                let depth = (fromCenter * dir0).sum()
                let floorDepth = minScale * r0
                if depth < floorDepth {
                    candidate += dir0 * (floorDepth - depth)
                }
            }
            if candidate != nextRest[i] {
                nextRest[i] = candidate
                mutated = true
            }
        }
        guard mutated else { return false }
        let metrics = Self.softRestMetrics(rest: nextRest, inverseMass: rig.inverseMass, triangles: rig.triangles)
        let minVol = max(0.1 * rig.volume, minScale * rig.volume)
        let maxVol = (1.0 + limit) * rig.volume
        plasticRest = nextRest
        plasticRestCenter = metrics.center
        plasticRestVolume = metrics.volume > 0 ? min(maxVol, max(minVol, metrics.volume)) : rig.volume
        return true
    }

    static func plasticStrain(rig: DeformableRig, state: DeformableState,
                              topology: DeformableTopology?) -> (max: Double, mean: Double) {
        if state.stretchRest == nil && state.restShape == nil { return (0, 0) }
        var peak = 0.0, sum = 0.0, count = 0
        if let stretchRest = state.stretchRest {
            let orig = topology?.stretch ?? rig.stretch
            let limit = min(stretchRest.count, orig.count)
            for k in 0..<limit {
                let r0 = orig[k].rest
                guard r0 > 1e-12 else { continue }
                let s = abs(stretchRest[k] - r0) / r0
                if s > peak { peak = s }
                sum += s
                count += 1
            }
        }
        if rig.kind == .soft, let restShape = state.restShape, restShape.count == rig.count {
            let metrics = softRestMetrics(rest: restShape, inverseMass: rig.inverseMass, triangles: rig.triangles)
            let spacing = max(rig.spacing, 1e-6)
            for i in 0..<rig.count {
                let origRel = rig.rest[i] - rig.center
                let curRel = restShape[i] - metrics.center
                let refDist = max(origRel.norm, spacing)
                let s = (curRel - origRel).norm / refDist
                if s > peak { peak = s }
                sum += s
                count += 1
            }
        }
        return (peak, count > 0 ? sum / Double(count) : 0)
    }
}
