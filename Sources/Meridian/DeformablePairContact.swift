import Foundation

/// Deterministic two-way contacts between pairs of deformables that both set
/// `collideOthers = true`. Reuses `DeformableHash` counting-sort grids and
/// processes pairs in strictly sorted entity-ID order so results are identical
/// across runs and platforms.
enum DeformablePairContact {
    struct Bounds {
        let low, high: D3

        func overlaps(_ other: Bounds, margin: Double) -> Bool {
            high.x + margin >= other.low.x && other.high.x + margin >= low.x
                && high.y + margin >= other.low.y && other.high.y + margin >= low.y
                && high.z + margin >= other.low.z && other.high.z + margin >= low.z
        }
    }

    static func bounds(of points: [D3], pad: Double = 0) -> Bounds {
        guard let first = points.first else { return Bounds(low: .zero, high: .zero) }
        var low = first, high = first
        for p in points {
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
        }
        if pad > 0 {
            let extent = D3(repeating: pad)
            low -= extent
            high += extent
        }
        return Bounds(low: low, high: high)
    }

    /// Resolve contacts across every overlapping pair `(a, b)` with `a < b`.
    static func resolve(_ solvers: inout [DeformableSolver], hash: inout DeformableHash) {
        let count = solvers.count
        guard count >= 2 else { return }
        var boxes = [Bounds]()
        boxes.reserveCapacity(count)
        for i in 0..<count {
            let skin = solvers[i].settings.resolvedThickness
            let extra = max(2 * skin, min(0.25 * solvers[i].rig.spacing, 8 * skin))
            boxes.append(bounds(of: solvers[i].x, pad: extra + 0.01))
        }
        solvers.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            for a in 0..<(count - 1) {
                for b in (a + 1)..<count {
                    guard boxes[a].overlaps(boxes[b], margin: 0) else { continue }
                    resolvePair(&base[a], &base[b], hash: &hash)
                }
            }
        }
    }

    private static func resolvePair(_ a: inout DeformableSolver, _ b: inout DeformableSolver,
                                    hash: inout DeformableHash) {
        let gap = a.settings.resolvedThickness + b.settings.resolvedThickness
        let mu = (a.settings.resolvedFriction * b.settings.resolvedFriction).squareRoot()
        let aRope = a.rig.kind == .rope, bRope = b.rig.kind == .rope
        if !bRope {
            resolveParticlesAgainstTriangles(&a, surface: &b, hash: &hash, gap: gap, mu: mu)
        }
        if !aRope {
            resolveParticlesAgainstTriangles(&b, surface: &a, hash: &hash, gap: gap, mu: mu)
        }
        if aRope && bRope {
            resolveRopeAgainstRope(&a, &b, hash: &hash, gap: gap, mu: mu)
        }
    }

    private static func resolveParticlesAgainstTriangles(_ points: inout DeformableSolver,
                                                         surface: inout DeformableSolver,
                                                         hash: inout DeformableHash,
                                                         gap: Double, mu: Double) {
        let triangles = surface.triangles
        guard !triangles.isEmpty, !points.x.isEmpty else { return }
        let isSoft = surface.rig.kind == .soft
        let maxPen = min(0.25 * surface.rig.spacing, 8 * gap)
        let pad = max(2 * gap, maxPen)
        let pBox = bounds(of: points.x, pad: pad)
        let cell = max(surface.rig.spacing, 2 * pad, 1e-3)
        hash.build(points.x, cell: cell)
        let reach = D3(repeating: pad)
        let grid = hash
        for k in stride(from: 0, to: triangles.count, by: 3) {
            let t0 = Int(triangles[k]), t1 = Int(triangles[k + 1]), t2 = Int(triangles[k + 2])
            let x0 = surface.x[t0], x1 = surface.x[t1], x2 = surface.x[t2]
            let tLow = pointwiseMin(pointwiseMin(x0, x1), x2) - reach
            let tHigh = pointwiseMax(pointwiseMax(x0, x1), x2) + reach
            guard tHigh.x >= pBox.low.x, tLow.x <= pBox.high.x,
                  tHigh.y >= pBox.low.y, tLow.y <= pBox.high.y,
                  tHigh.z >= pBox.low.z, tLow.z <= pBox.high.z else { continue }
            let prior0 = surface.prior[t0], prior1 = surface.prior[t1], prior2 = surface.prior[t2]
            let before = (prior1 - prior0).crossed(with: prior2 - prior0)
            grid.visit(low: tLow, high: tHigh) { i in
                let p = points.x[i]
                guard p.x >= tLow.x, p.y >= tLow.y, p.z >= tLow.z,
                      p.x <= tHigh.x, p.y <= tHigh.y, p.z <= tHigh.z else { return }
                let qa = surface.x[t0], qb = surface.x[t1], qc = surface.x[t2]
                let on = RigidBody.closest(p, qa, qb, qc)
                let offset = p - on
                var distance = offset.norm
                guard distance < pad else { return }
                let e1 = qb - qa, e2 = qc - qa
                let cross = e1.crossed(with: e2)
                let size = cross.norm
                guard size > 1e-18 else { return }
                let r = on - qa
                let d11 = (e1 * e1).sum(), d12 = (e1 * e2).sum(), d22 = (e2 * e2).sum()
                let det = d11 * d22 - d12 * d12
                guard det > 1e-24 else { return }
                let re1 = (r * e1).sum(), re2 = (r * e2).sum()
                let rawV = (d22 * re1 - d12 * re2) / det
                let rawW = (d11 * re2 - d12 * re1) / det
                let rawU = 1.0 - rawV - rawW
                let minBary = min(rawU, min(rawV, rawW))
                let frontBefore = ((points.prior[i] - prior0) * before).sum() >= 0
                let facing: D3
                if isSoft {
                    facing = cross / size
                } else {
                    facing = frontBefore ? (cross / size) : (cross / -size)
                }
                let signedDot = (offset * facing).sum()
                var out = facing
                if signedDot < 0 {
                    let interior = minBary > 1e-6
                    let seamCross = frontBefore && minBary >= -1e-6 && distance > 1e-12
                        && abs(signedDot) >= 0.7 * distance
                    if interior || seamCross {
                        distance = -distance
                    } else if distance >= gap {
                        return
                    } else if distance > 1e-9 {
                        out = offset / distance
                    }
                } else if distance >= gap {
                    return
                } else if distance > 1e-9 {
                    out = offset / distance
                }
                let u = max(0.0, min(1.0, rawU))
                let v = max(0.0, min(1.0, rawV))
                let w = max(0.0, min(1.0, rawW))
                let wi = points.weight[i]
                let w0 = surface.weight[t0] * u
                let w1 = surface.weight[t1] * v
                let w2 = surface.weight[t2] * w
                let sum = wi + w0 * u + w1 * v + w2 * w
                guard sum > 0 else { return }
                let pen = gap - distance
                guard pen > 0 else { return }
                let push = out * (pen / sum)
                points.x[i] += push * wi
                surface.x[t0] -= push * w0
                surface.x[t1] -= push * w1
                surface.x[t2] -= push * w2
                guard mu > 0 else { return }
                let dpP = points.x[i] - points.prior[i]
                let dp0 = surface.x[t0] - prior0
                let dp1 = surface.x[t1] - prior1
                let dp2 = surface.x[t2] - prior2
                let dpT = dp0 * u + dp1 * v + dp2 * w
                let rel = dpP - dpT
                let slide = rel - out * (rel * out).sum()
                let slip = slide.norm
                guard slip > 1e-12 else { return }
                let factor = min(1.0, mu * pen / slip) / sum
                let drag = slide * factor
                points.x[i] -= drag * wi
                surface.x[t0] += drag * w0
                surface.x[t1] += drag * w1
                surface.x[t2] += drag * w2
            }
        }
    }

    private static func resolveRopeAgainstRope(_ a: inout DeformableSolver, _ b: inout DeformableSolver,
                                               hash: inout DeformableHash, gap: Double, mu: Double) {
        let na = a.x.count - 1, nb = b.x.count - 1
        guard na > 0, nb > 0 else { return }
        let cell = max(2 * gap, max(a.rig.spacing, b.rig.spacing), 1e-3)
        hash.build(b.x, cell: cell)
        let reach = D3(repeating: gap + 1.5 * b.rig.spacing)
        let grid = hash
        let brokenA = a.brokenStretch, brokenB = b.brokenStretch
        for i in 0..<na {
            if !brokenA.isEmpty, brokenA[i] { continue }
            let p1 = a.x[i], q1 = a.x[i + 1]
            let low = pointwiseMin(p1, q1) - reach
            let high = pointwiseMax(p1, q1) + reach
            grid.visit(low: low, high: high) { j in
                guard j < nb else { return }
                if !brokenB.isEmpty, brokenB[j] { return }
                let cp1 = a.x[i], cq1 = a.x[i + 1]
                let p2 = b.x[j], q2 = b.x[j + 1]
                let (s, t) = DeformableSolver.nearest(cp1, cq1, p2, q2)
                let onA = cp1 + (cq1 - cp1) * s
                let onB = p2 + (q2 - p2) * t
                let offset = onA - onB
                let distance = offset.norm
                guard distance < gap, distance > 1e-9 else { return }
                let s0 = 1.0 - s, t0 = 1.0 - t
                let wa0 = a.weight[i] * s0, wa1 = a.weight[i + 1] * s
                let wb0 = b.weight[j] * t0, wb1 = b.weight[j + 1] * t
                let sum = wa0 * s0 + wa1 * s + wb0 * t0 + wb1 * t
                guard sum > 0 else { return }
                let pen = gap - distance
                let normal = offset / distance
                let push = normal * (pen / sum)
                a.x[i] += push * wa0
                a.x[i + 1] += push * wa1
                b.x[j] -= push * wb0
                b.x[j + 1] -= push * wb1
                guard mu > 0 else { return }
                let dpA = (a.x[i] - a.prior[i]) * s0 + (a.x[i + 1] - a.prior[i + 1]) * s
                let dpB = (b.x[j] - b.prior[j]) * t0 + (b.x[j + 1] - b.prior[j + 1]) * t
                let rel = dpA - dpB
                let slide = rel - normal * (rel * normal).sum()
                let slip = slide.norm
                guard slip > 1e-12 else { return }
                let drag = slide * (min(1.0, mu * pen / slip) / sum)
                a.x[i] -= drag * wa0
                a.x[i + 1] -= drag * wa1
                b.x[j] += drag * wb0
                b.x[j + 1] += drag * wb1
            }
        }
    }
}
