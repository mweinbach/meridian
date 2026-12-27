import Foundation

/// Non-overlapping lookup key for accumulating per-tick Coulomb friction across
/// substeps for a single `(mass, triangle, part, feature)` face contact.
struct DeformableFaceKey: Hashable, Sendable {
    let mass: Int
    let triangle: Int
    let part: Int
    let feature: Int
}

/// One face-vs-rigid-body touch recorded during a deformable substep for two-way
/// dynamic impulse exchange and end-of-tick Coulomb friction.
/// `normal` is a unit vector pointing from the rigid body toward the triangle.
struct DeformableFaceStrike {
    let a, b, c: Int
    let u, v, w: Double
    let mass: Int
    let normal: D3
    let liftA, liftB, liftC: D3
    let left, borne: Double
    let arm, surface: D3
    let friction: Double
    let key: DeformableFaceKey
}

struct FaceHit {
    let u, v, w: Double
    /// Unit vector pointing from the rigid body toward the triangle.
    let normal: D3
    let depth: Double
    /// Point on the triangle surface (before thickness offset).
    let onTriangle: D3
    /// True when the rigid feature crossed past the triangle plane.
    let crossed: Bool
    let part: Int
    let feature: Int
    /// World-space lever at first contact, before the body finished its arc.
    var impactArm: D3? = nil
}

extension DeformableSolver {
    /// Link interiors and cloth / soft faces share the weighted projection,
    /// impulse exchange and Coulomb friction path. Visit in collider and element order.
    mutating func collideFaces(_ frame: inout DeformableFrame, h: Double, stampBase: UInt32) {
        let rope = rig.kind == .rope
        let triCount = rope ? stretch.count : triangles.count / 3
        guard triCount > 0, !frame.colliders.isEmpty else { return }
        let skin = settings.resolvedThickness
        let own = settings.resolvedFriction
        let isSoft = rig.kind == .soft
        let slices = Game.timeStep / h

        // Overall deformable bounds for fast collider rejection.
        var meshLow = x[0]
        var meshHigh = meshLow
        var maxVertexMove = 0.0
        for i in 0..<x.count {
            let p = x[i]
            meshLow = pointwiseMin(meshLow, pointwiseMin(prior[i], p))
            meshHigh = pointwiseMax(meshHigh, pointwiseMax(prior[i], p))
            let d = p - prior[i]
            maxVertexMove = max(maxVertexMove, (d * d).sum())
        }
        maxVertexMove = maxVertexMove.squareRoot()

        // Filter colliders whose padded world AABB overlaps this deformable.
        var active = [(index: Int, low: D3, high: D3, maxPen: Double)]()
        active.reserveCapacity(min(frame.colliders.count, 16))
        for c in frame.colliders.indices {
            let collider = frame.colliders[c]
            let body = collider.body
            let ext = body.extent
            let linMove = (collider.pathVelocity * h).absolute
            let angPad = min(2, collider.angular.norm * h) * collider.reach
            let pad = D3(repeating: skin + angPad + 0.05) + linMove
            let cLow = body.position - ext - pad
            let cHigh = body.position + ext + pad
            guard cLow.x <= meshHigh.x && cHigh.x >= meshLow.x &&
                cLow.y <= meshHigh.y && cHigh.y >= meshLow.y &&
                cLow.z <= meshHigh.z && cHigh.z >= meshLow.z else { continue }
            let maxPen = min(0.35, collider.reach + skin + maxVertexMove + linMove.norm + angPad + 0.04)
            active.append((c, cLow, cHigh, maxPen))
        }
        guard !active.isEmpty else { return }

        // Sort once, then refit the nodes to the moving triangles each substep.
        let useTree = triCount > 512 && (active.count >= 4 || triCount >= 4096)
        var tree: BoundsTree?
        var candidates = [Int]()
        if useTree {
            if faceLows.count != triCount {
                faceLows = [D3](repeating: .zero, count: triCount)
                faceHighs = [D3](repeating: .zero, count: triCount)
            }
            let t = triangles
            for ti in 0..<triCount {
                let k = ti * 3
                let a = rope ? ti : Int(t[k])
                let b = rope ? ti + 1 : Int(t[k + 1])
                let c = rope ? b : Int(t[k + 2])
                let lo = pointwiseMin(pointwiseMin(prior[a], prior[b]), prior[c])
                let hi = pointwiseMax(pointwiseMax(prior[a], prior[b]), prior[c])
                faceLows[ti] = pointwiseMin(lo, pointwiseMin(pointwiseMin(x[a], x[b]), x[c]))
                faceHighs[ti] = pointwiseMax(hi, pointwiseMax(pointwiseMax(x[a], x[b]), x[c]))
            }
            if faceTree.items.count == triCount {
                faceTree.refit(low: faceLows, high: faceHighs)
            } else {
                faceTree = BoundsTree(low: faceLows, high: faceHighs)
            }
            tree = faceTree
            candidates.reserveCapacity(64)
        }

        let t = triangles
        var hits = [FaceHit]()
        hits.reserveCapacity(12)

        for entry in active {
            let cIndex = entry.index
            let collider = frame.colliders[cIndex]
            let body = collider.body
            let mu = (own * collider.friction).squareRoot()
            let cLow = entry.low
            let cHigh = entry.high
            let maxPen = entry.maxPen
            let exempt = collider.exempt
            let priorCenter = body.position - collider.pathVelocity * h
            let taker = collider.mass.map { frame.masses[$0] }
            let slot = collider.mass.map(Int32.init) ?? Self.world
            let cStamp = (stampBase &+ UInt32(cIndex) &+ 1) == 0 ? 1 : (stampBase &+ UInt32(cIndex) &+ 1)

            func processTriangle(_ ti: Int) {
                faceVisits += 1
                let k = ti * 3
                if rope && !brokenStretch.isEmpty && brokenStretch[ti] { return }
                let ia = rope ? ti : Int(t[k])
                let ib = rope ? ti + 1 : Int(t[k + 1])
                // A link uses just the first two barycentric weights.
                let ic = rope ? ib : Int(t[k + 2])
                // When all three vertices were already resolved against this exact convex
                // collider in the particle pass, skip redundant face/edge double-counting.
                let hitA = faceColliderStamp[ia] == cStamp
                let hitB = faceColliderStamp[ib] == cStamp
                let hitC = faceColliderStamp[ic] == cStamp
                if hitA && hitB && hitC && body.triangleSurface == nil {
                    return
                }
                if let exempt {
                    if (ia < exempt.count && exempt[ia]) ||
                        (ib < exempt.count && exempt[ib]) ||
                        (ic < exempt.count && exempt[ic]) {
                        return
                    }
                }
                let pa = x[ia]
                let pb = x[ib]
                let pc = x[ic]
                let lo = pointwiseMin(pointwiseMin(prior[ia], prior[ib]), prior[ic])
                let tLow = pointwiseMin(lo, pointwiseMin(pointwiseMin(pa, pb), pc))
                if tLow.x > cHigh.x || tLow.y > cHigh.y || tLow.z > cHigh.z { return }
                let hi = pointwiseMax(pointwiseMax(prior[ia], prior[ib]), prior[ic])
                let tHigh = pointwiseMax(hi, pointwiseMax(pointwiseMax(pa, pb), pc))
                if tHigh.x < cLow.x || tHigh.y < cLow.y || tHigh.z < cLow.z { return }

                hits.removeAll(keepingCapacity: true)
                let trajectory = DeformableRigidSweep(collider, h: h, start: (prior[ia], prior[ib], prior[ic]),
                                                      end: (pa, pb, pc))
                let mesh = body.triangleSurface
                let swept = mesh == nil && trajectory.needsSweep(skin: skin)
                    ? trajectory.convexHit(collider, skin: skin, rope: rope, work: &contactWork) : nil
                if let mesh {
                    Self.meshHits(mesh, collider: collider, h: h, skin: skin,
                                  start: trajectory.start, end: trajectory.end, rope: rope, into: &hits, work: &contactWork)
                } else if let hit = swept, hit.crossed || rope {
                    // The first separating side takes precedence over an end
                    // manifold, which may already be on the opposite side.
                    hits.append(hit)
                } else if rope {
                    if let hit = Self.linkHit(collider, h: h, skin: skin, from: prior[ia], prior[ib],
                                              to: pa, pb, work: &contactWork) {
                        hits.append(hit)
                    }
                } else {
                    let e1 = pb - pa
                    let e2 = pc - pa
                    let cross = e1.crossed(with: e2)
                    let area2 = cross.norm
                    guard area2 > 1e-12 else { return }
                    let unitN = cross / area2

                    // Outward-facing normal toward the rigid body (`-facing` pushes triangle away).
                    let qa = ia < prior.count ? prior[ia] : pa
                    let qb = ib < prior.count ? prior[ib] : pb
                    let qc = ic < prior.count ? prior[ic] : pc
                    let priorCross = (qb - qa).crossed(with: qc - qa)
                    let priorRef = priorCross.norm > 1e-12 ? priorCross : cross
                    let facing: D3
                    if isSoft {
                        // Closed soft bodies are guaranteed outward-wound by `DeformableRig`.
                        facing = unitN
                    } else {
                        let centerSide = ((priorCenter - qa) * priorRef).sum()
                        if abs(centerSide) > 1e-6 {
                            facing = centerSide >= 0 ? unitN : -unitN
                        } else {
                            let curSide = ((body.position - pa) * unitN).sum()
                            facing = curSide >= 0 ? unitN : -unitN
                        }
                    }

                    Self.detectTriangleRigid(
                        pa: pa, pb: pb, pc: pc,
                        hitA: hitA, hitB: hitB, hitC: hitC,
                        qa: qa, priorRef: priorRef,
                        facing: facing, isSoft: isSoft,
                        body: body, collider: collider, h: h,
                        skin: skin, maxPen: maxPen,
                        into: &hits
                    )
                    // A sweep starting inside the skin has only one witness.
                    // Prefer the resting face's distinct supporting features.
                    if hits.isEmpty, let swept { hits.append(swept) }
                }
                guard !hits.isEmpty else { return }

                let wa = weight[ia]
                let wb = weight[ib]
                let wc = weight[ic]
                for hit in hits {
                    let curTri = x[ia] * hit.u + x[ib] * hit.v + x[ic] * hit.w
                    let before = collider.mass.map { frame.masses[$0].sweepShift - collider.appliedShift } ?? .zero
                    let depth = hit.depth - ((curTri - hit.onTriangle - before) * hit.normal).sum()
                    guard depth > 1e-7 else { continue }
                    // Avoid double-counting non-crossing exact vertex contacts already handled by `collide`.
                    let vertexHit = (hit.u > 0.9999 && hitA) || (hit.v > 0.9999 && hitB) || (hit.w > 0.9999 && hitC)
                    if vertexHit { continue }

                    let wTri = hit.u * hit.u * wa + hit.v * hit.v * wb + hit.w * hit.w * wc
                    let contactPt = curTri
                    let lever = hit.impactArm ?? (contactPt - body.position)
                    let surfVel = collider.linear + collider.angular.crossed(with: lever)
                    under += surfVel
                    contacts += 1
                    if hit.u > 0.05 { touched[ia] = touched[ia] == Self.untouched || touched[ia] == slot ? slot : Self.world }
                    if hit.v > 0.05 { touched[ib] = touched[ib] == Self.untouched || touched[ib] == slot ? slot : Self.world }
                    if hit.w > 0.05 { touched[ic] = touched[ic] == Self.untouched || touched[ic] == slot ? slot : Self.world }

                    if let m = collider.mass, let taker {
                        let arm = lever
                        let yield: (share: Double, step: Double) = wTri > 1e-18
                            ? taker.yield(to: wTri, slices: slices)
                            : (0, 0)
                        var liftA = D3.zero
                        var liftB = D3.zero
                        var liftC = D3.zero
                        if wTri > 1e-18 && yield.step > 0 {
                            let lambda = (depth * yield.step) / wTri
                            liftA = hit.normal * (lambda * hit.u * wa)
                            liftB = hit.normal * (lambda * hit.v * wb)
                            liftC = hit.normal * (lambda * hit.w * wc)
                            x[ia] += liftA
                            x[ib] += liftB
                            x[ic] += liftC
                        }
                        let left = frame.masses[m].reconcile(depth * (1.0 - yield.step), normal: hit.normal,
                                                            motion: collider.pathVelocity * h, skin: skin)
                        let borne = 1.0 - yield.share
                        let key = DeformableFaceKey(mass: m, triangle: ti, part: hit.part, feature: hit.feature)
                        faceStruck.append(DeformableFaceStrike(
                            a: ia, b: ib, c: ic,
                            u: hit.u, v: hit.v, w: hit.w,
                            mass: m, normal: hit.normal,
                            liftA: liftA, liftB: liftB, liftC: liftC,
                            left: left, borne: borne,
                            arm: arm, surface: surfVel,
                            friction: mu, key: key
                        ))
                    } else if wTri > 1e-18 {
                        let lambda = depth / wTri
                        let da = hit.normal * (lambda * hit.u * wa)
                        let db = hit.normal * (lambda * hit.v * wb)
                        let dc = hit.normal * (lambda * hit.w * wc)
                        x[ia] += da
                        x[ib] += db
                        x[ic] += dc
                        if mu > 0 {
                            let dispA = x[ia] - prior[ia]
                            let dispB = x[ib] - prior[ib]
                            let dispC = x[ic] - prior[ic]
                            let triDisp = dispA * hit.u + dispB * hit.v + dispC * hit.w
                            var slide = triDisp - surfVel * h
                            slide -= hit.normal * (slide * hit.normal).sum()
                            let slip = slide.norm
                            if slip > 1e-12 {
                                let factor = min(1.0, mu * depth / slip) / wTri
                                let corr = slide * factor
                                x[ia] -= corr * (hit.u * wa)
                                x[ib] -= corr * (hit.v * wb)
                                x[ic] -= corr * (hit.w * wc)
                            }
                        }
                    }
                }
            }

            if let tree {
                candidates.removeAll(keepingCapacity: true)
                tree.overlapping(cLow, cHigh) { candidates.append($0) }
                candidates.sort()
                for ti in candidates { processTriangle(ti) }
            } else {
                for ti in 0..<triCount { processTriangle(ti) }
            }
        }
    }

    /// Resolve two-way normal impulses for face-vs-rigid-body strikes recorded this substep.
    /// Runs immediately after `exchange` so `crowd` includes both particle and face strikes.
    mutating func exchangeFaces(_ frame: inout DeformableFrame, h: Double) {
        guard !faceStruck.isEmpty else { return }
        let invH = 1.0 / h
        for strike in faceStruck {
            let m = strike.mass
            let mass = frame.masses[m]
            frame.masses[m].crowd += 1
            let ia = strike.a
            let ib = strike.b
            let ic = strike.c
            let wa = weight[ia]
            let wb = weight[ib]
            let wc = weight[ic]
            let freeA = v[ia] - strike.liftA * invH
            let freeB = v[ib] - strike.liftB * invH
            let freeC = v[ic] - strike.liftC * invH
            let free = freeA * strike.u + freeB * strike.v + freeC * strike.w
            let there = strike.surface + mass.ahead * strike.borne + mass.kick + mass.twist.crossed(with: strike.arm)
            let closing = ((free - there) * strike.normal).sum() - Self.partRate * strike.left / Game.timeStep
            var press = 0.0
            if closing < 0 {
                let wTri = strike.u * strike.u * wa + strike.v * strike.v * wb + strike.w * strike.w * wc
                let denom = wTri + mass.inverse(at: strike.arm, along: strike.normal)
                if denom > 1e-18 {
                    press = -closing / denom
                    v[ia] = freeA + strike.normal * (press * strike.u * wa)
                    v[ib] = freeB + strike.normal * (press * strike.v * wb)
                    if ic != ib { v[ic] = freeC + strike.normal * (press * strike.w * wc) }
                    frame.masses[m].take(strike.normal * -press, at: strike.arm)
                } else {
                    v[ia] = freeA
                    v[ib] = freeB
                    if ic != ib { v[ic] = freeC }
                }
            } else {
                v[ia] = freeA
                v[ib] = freeB
                if ic != ib { v[ic] = freeC }
            }
            if let existing = faceRubIndex[strike.key] {
                faceRubs[existing] = (strike, faceRubs[existing].press + press)
            } else {
                faceRubIndex[strike.key] = faceRubs.count
                faceRubs.append((strike, press))
            }
        }
        faceStruck.removeAll(keepingCapacity: true)
    }

    /// Apply once-per-tick Coulomb friction for face-vs-rigid-body contacts, mirroring `rub`.
    mutating func rubFaces(_ frame: inout DeformableFrame) {
        guard !faceRubs.isEmpty, !began.isEmpty else { return }
        for (strike, press) in faceRubs where press > 0 && strike.friction > 0 {
            let ia = strike.a
            let ib = strike.b
            let ic = strike.c
            guard ia < began.count && ib < began.count && ic < began.count else { continue }
            let m = strike.mass
            let mass = frame.masses[m]
            let wa = weight[ia]
            let wb = weight[ib]
            let wc = weight[ic]
            let there = mass.linear + mass.kick + (mass.angular + mass.twist).crossed(with: strike.arm)
            let dA = x[ia] - began[ia]
            let dB = x[ib] - began[ib]
            let dC = x[ic] - began[ic]
            let triVel = (dA * strike.u + dB * strike.v + dC * strike.w) / Game.timeStep
            var slide = triVel - there
            slide -= strike.normal * (slide * strike.normal).sum()
            let slip = slide.norm
            guard slip > 1e-12 else { continue }
            let along = slide / slip
            let wTri = strike.u * strike.u * wa + strike.v * strike.v * wb + strike.w * strike.w * wc
            let denom = wTri + mass.inverse(at: strike.arm, along: along)
            guard denom > 1e-18 else { continue }
            let drag = min(slip / denom, strike.friction * press)
            v[ia] -= along * (drag * strike.u * wa)
            v[ib] -= along * (drag * strike.v * wb)
            v[ic] -= along * (drag * strike.w * wc)
            frame.masses[m].take(along * drag, at: strike.arm)
        }
    }

    // MARK: - Narrowphase geometry

    /// Clamped closest point on triangle `(a, b, c)` to `p`, with barycentric weights summing to 1.
    static func closestBarycentric(_ p: D3, _ a: D3, _ b: D3, _ c: D3) -> (point: D3, u: Double, v: Double, w: Double) {
        let ab = b - a
        let ac = c - a
        // A squashed triangle is its longest segment. In particular the
        // Voronoi edge divisions below need two distinct endpoints.
        let area = ab.crossed(with: ac)
        let ab2 = (ab * ab).sum(), ac2 = (ac * ac).sum()
        if (area * area).sum() <= 1e-24 * max(ab2, ac2) * max(ab2, ac2) {
            let bc = c - b, bc2 = (bc * bc).sum()
            let fromB = bc2 > max(ab2, ac2)
            let start = fromB ? b : a
            let axis = fromB ? bc : (ab2 >= ac2 ? ab : ac)
            let size = (axis * axis).sum()
            let t = size > 1e-18 ? max(0, min(1, ((p - start) * axis).sum() / size)) : 0
            let on = start + axis * t
            if fromB { return (on, 0, 1 - t, t) }
            return ab2 >= ac2 ? (on, 1 - t, t, 0) : (on, 1 - t, 0, t)
        }
        let ap = p - a
        let d1 = (ab * ap).sum()
        let d2 = (ac * ap).sum()
        if d1 <= 0 && d2 <= 0 { return (a, 1, 0, 0) }

        let bp = p - b
        let d3 = (ab * bp).sum()
        let d4 = (ac * bp).sum()
        if d3 >= 0 && d4 <= d3 { return (b, 0, 1, 0) }

        let vc = d1 * d4 - d3 * d2
        if vc <= 0 && d1 >= 0 && d3 <= 0 {
            let v = d1 / (d1 - d3)
            return (a + ab * v, 1 - v, v, 0)
        }

        let cp = p - c
        let d5 = (ab * cp).sum()
        let d6 = (ac * cp).sum()
        if d6 >= 0 && d5 <= d6 { return (c, 0, 0, 1) }

        let vb = d5 * d2 - d1 * d6
        if vb <= 0 && d2 >= 0 && d6 <= 0 {
            let w = d2 / (d2 - d6)
            return (a + ac * w, 1 - w, 0, w)
        }

        let va = d3 * d6 - d5 * d4
        if va <= 0 && d4 - d3 >= 0 && d5 - d6 >= 0 {
            let w = (d4 - d3) / ((d4 - d3) + (d5 - d6))
            return (b + (c - b) * w, 0, 1 - w, w)
        }

        let sum = va + vb + vc
        guard sum > 1e-24 else { return (a, 1, 0, 0) }
        let inv = 1.0 / sum
        let v = max(0, min(1, vb * inv))
        let w = max(0, min(1 - v, vc * inv))
        let u = 1.0 - v - w
        return (a * u + b * v + c * w, u, v, w)
    }

    private static func testPointAgainstTriangle(
        _ point: D3, radius: Double,
        pa: D3, pb: D3, pc: D3,
        facing: D3, isSoft: Bool,
        skin: Double, maxPen: Double,
        part: Int = 0, feature: Int, into hits: inout [FaceHit]
    ) {
        let closest = closestBarycentric(point, pa, pb, pc)
        let diff = point - closest.point
        let signed = (diff * facing).sum()
        let target = radius + skin
        if signed >= target { return }
        if signed < -maxPen { return }

        let inPlane = diff - facing * signed
        let planeDist = inPlane.norm
        if planeDist <= 1e-5 {
            // Point projects directly onto the triangle face or one of its edges/diagonals.
            let depth = target - signed
            if depth > 1e-7 {
                hits.append(FaceHit(
                    u: closest.u, v: closest.v, w: closest.w,
                    normal: -facing, depth: depth,
                    onTriangle: closest.point, crossed: signed < 0, part: part, feature: feature
                ))
            }
            return
        }

        let dist = diff.norm
        guard dist < target else { return }
        if isSoft && signed < 0 { return }
        let out: D3 = dist > 1e-12 ? diff / dist : facing
        hits.append(FaceHit(
            u: closest.u, v: closest.v, w: closest.w,
            normal: -out, depth: target - dist,
            onTriangle: closest.point, crossed: false, part: part, feature: feature
        ))
    }

    static func closestSegmentTriangle(
        _ s0: D3, _ s1: D3,
        _ pa: D3, _ pb: D3, _ pc: D3,
        facing: D3
    ) -> (segPt: D3, triPt: D3, u: Double, v: Double, w: Double, dist2: Double) {
        let seg = s1 - s0
        // Plane intersection check first.
        let denom = (seg * facing).sum()
        if abs(denom) > 1e-12 {
            let t = ((pa - s0) * facing).sum() / denom
            if t >= 0 && t <= 1 {
                let hit = s0 + seg * t
                let c = closestBarycentric(hit, pa, pb, pc)
                let d = hit - c.point
                let d2 = (d * d).sum()
                if d2 <= 1e-12 {
                    return (hit, c.point, c.u, c.v, c.w, d2)
                }
            }
        }
        let c0 = closestBarycentric(s0, pa, pb, pc)
        let d0 = s0 - c0.point
        var bestSeg = s0
        var best = c0
        var bestD2 = (d0 * d0).sum()

        let c1 = closestBarycentric(s1, pa, pb, pc)
        let d1 = s1 - c1.point
        let d12 = (d1 * d1).sum()
        if d12 < bestD2 { bestD2 = d12; bestSeg = s1; best = c1 }

        // Test segment against all three triangle edges.
        let edges: [(D3, D3, Int)] = [(pa, pb, 0), (pb, pc, 1), (pc, pa, 2)]
        for (e0, e1, edgeIdx) in edges {
            let (ts, te) = nearest(s0, s1, e0, e1)
            let ps = s0 + seg * ts
            let pe = e0 + (e1 - e0) * te
            let diff = ps - pe
            let d2 = (diff * diff).sum()
            if d2 < bestD2 {
                bestD2 = d2
                bestSeg = ps
                switch edgeIdx {
                case 0: best = (pe, 1 - te, te, 0)
                case 1: best = (pe, 0, 1 - te, te)
                default: best = (pe, te, 0, 1 - te)
                }
            }
        }
        return (bestSeg, best.point, best.u, best.v, best.w, bestD2)
    }

    private static func testEdgeAgainstBox(
        l0: D3, l1: D3, half: D3,
        edgeIndex: Int, body: RigidBody,
        skin: Double, part: Int = 0, feature: Int,
        into hits: inout [FaceHit]
    ) {
        let seg = l1 - l0
        let segLen2 = (seg * seg).sum()
        guard segLen2 > 1e-18 else { return }

        // Quick slab check against box padded by `skin`.
        let padHalf = half + D3(repeating: skin)
        let eLow = pointwiseMin(l0, l1)
        let eHigh = pointwiseMax(l0, l1)
        guard eLow.x <= padHalf.x && eHigh.x >= -padHalf.x &&
            eLow.y <= padHalf.y && eHigh.y >= -padHalf.y &&
            eLow.z <= padHalf.z && eHigh.z >= -padHalf.z else { return }

        // Find intersection interval with unpadded AABB `[-half, half]`.
        var tMin = 0.0
        var tMax = 1.0
        var intersects = true
        for axis in 0..<3 {
            let o = l0[axis]
            let d = seg[axis]
            let h = half[axis]
            if abs(d) < 1e-12 {
                if o < -h || o > h { intersects = false; break }
            } else {
                let inv = 1.0 / d
                var t1 = (-h - o) * inv
                var t2 = (h - o) * inv
                if t1 > t2 { swap(&t1, &t2) }
                tMin = max(tMin, t1)
                tMax = min(tMax, t2)
                if tMin > tMax { intersects = false; break }
            }
        }

        let bestT: Double
        if intersects {
            bestT = 0.5 * (tMin + tMax)
        } else {
            // Find closest parameter along the segment to the AABB by checking
            // segment-vs-12-edges, slab-plane crossings, and endpoints.
            func dist2ToBox(_ t: Double) -> Double {
                let p = l0 + seg * t
                let c = pointwiseMin(half, pointwiseMax(-half, p))
                let d = p - c
                return (d * d).sum()
            }
            var tBest = 0.0
            var dBest = dist2ToBox(0.0)
            let d1 = dist2ToBox(1.0)
            if d1 < dBest { dBest = d1; tBest = 1.0 }
            for axis in 0..<3 {
                let d = seg[axis]
                if abs(d) > 1e-12 {
                    for sign in [-1.0, 1.0] {
                        let tc = (sign * half[axis] - l0[axis]) / d
                        if tc > 0 && tc < 1 {
                            let dd = dist2ToBox(tc)
                            if dd < dBest { dBest = dd; tBest = tc }
                        }
                    }
                }
            }
            let a1List = [(0, 1, 2), (1, 2, 0), (2, 0, 1)]
            for (uA, vA, wA) in a1List {
                for sv in [-1.0, 1.0] {
                    for sw in [-1.0, 1.0] {
                        var b0 = D3.zero
                        var b1 = D3.zero
                        b0[uA] = -half[uA]; b1[uA] = half[uA]
                        b0[vA] = sv * half[vA]; b1[vA] = sv * half[vA]
                        b0[wA] = sw * half[wA]; b1[wA] = sw * half[wA]
                        let (ts, _) = nearest(l0, l1, b0, b1)
                        let dd = dist2ToBox(ts)
                        if dd < dBest { dBest = dd; tBest = ts }
                    }
                }
            }
            guard dBest < skin * skin else { return }
            bestT = tBest
        }

        guard bestT > 0.01 && bestT < 0.99 else { return }
        let localPt = l0 + seg * bestT
        let worldPt = body.position + body.basis.rotate(localPt)
        let surf = body.surface(at: worldPt)
        let depth = skin - surf.distance
        guard depth > 1e-7 else { return }

        let u, v, w: Double
        switch edgeIndex {
        case 0: (u, v, w) = (1 - bestT, bestT, 0)
        case 1: (u, v, w) = (0, 1 - bestT, bestT)
        default: (u, v, w) = (bestT, 0, 1 - bestT)
        }
        hits.append(FaceHit(
            u: u, v: v, w: w,
            normal: surf.normal, depth: depth,
            onTriangle: worldPt, crossed: intersects, part: part, feature: feature
        ))
    }

    private static func detectTriangleRigid(
        pa: D3, pb: D3, pc: D3,
        hitA: Bool, hitB: Bool, hitC: Bool,
        qa: D3, priorRef: D3,
        facing: D3, isSoft: Bool,
        body: RigidBody, collider: DeformableCollider, h: Double,
        skin: Double, maxPen: Double,
        into hits: inout [FaceHit]
    ) {
        switch body.shape?.form {
        case nil:
            if body.radius > 0 {
                // Sphere: closest point on triangle vs sphere center.
                testPointAgainstTriangle(
                    body.position, radius: body.radius,
                    pa: pa, pb: pb, pc: pc,
                    facing: facing, isSoft: isSoft,
                    skin: skin, maxPen: maxPen,
                    feature: 0, into: &hits
                )
            } else {
                // Box: test all 8 oriented corners against triangle.
                let bx = body.basis.x * body.half.x
                let by = body.basis.y * body.half.y
                let bz = body.basis.z * body.half.z
                let pos = body.position
                var cid = 0
                for sx in [-1.0, 1.0] {
                    let ox = bx * sx
                    for sy in [-1.0, 1.0] {
                        let oxy = ox + by * sy
                        for sz in [-1.0, 1.0] {
                            let corner = pos + oxy + bz * sz
                            testPointAgainstTriangle(
                                corner, radius: 0,
                                pa: pa, pb: pb, pc: pc,
                                facing: facing, isSoft: isSoft,
                                skin: skin, maxPen: maxPen,
                                feature: cid, into: &hits
                            )
                            cid += 1
                        }
                    }
                }
                // Also test interior of un-stamped triangle edges against the oriented box for edge-piercing cases.
                let la = body.basis.inverse(pa - pos)
                let lb = body.basis.inverse(pb - pos)
                let lc = body.basis.inverse(pc - pos)
                if !(hitA || hitB) {
                    testEdgeAgainstBox(l0: la, l1: lb, half: body.half, edgeIndex: 0, body: body, skin: skin, feature: 16, into: &hits)
                }
                if !(hitB || hitC) {
                    testEdgeAgainstBox(l0: lb, l1: lc, half: body.half, edgeIndex: 1, body: body, skin: skin, feature: 17, into: &hits)
                }
                if !(hitC || hitA) {
                    testEdgeAgainstBox(l0: lc, l1: la, half: body.half, edgeIndex: 2, body: body, skin: skin, feature: 18, into: &hits)
                }
            }

        case .capsule(let axis, let halfLen, let radius):
            let dir = body.basis[axis]
            let p0 = body.position - dir * halfLen
            let p1 = body.position + dir * halfLen
            let pair = closestSegmentTriangle(p0, p1, pa, pb, pc, facing: facing)
            testPointAgainstTriangle(
                pair.segPt, radius: radius,
                pa: pa, pb: pb, pc: pc,
                facing: facing, isSoft: isSoft,
                skin: skin, maxPen: maxPen,
                feature: 0, into: &hits
            )
            // Also test capsule endpoints so a penetrating tip or flat-lying capsule stays supported.
            if (p0 - pair.segPt).norm > 1e-4 {
                testPointAgainstTriangle(
                    p0, radius: radius,
                    pa: pa, pb: pb, pc: pc,
                    facing: facing, isSoft: isSoft,
                    skin: skin, maxPen: maxPen,
                    feature: 1, into: &hits
                )
            }
            if (p1 - pair.segPt).norm > 1e-4 {
                testPointAgainstTriangle(
                    p1, radius: radius,
                    pa: pa, pb: pb, pc: pc,
                    facing: facing, isSoft: isSoft,
                    skin: skin, maxPen: maxPen,
                    feature: 2, into: &hits
                )
            }

        case .cylinder(let axis, let halfLen, let radius):
            let dir = body.basis[axis]
            let uAxis = body.basis[(axis + 1) % 3]
            let vAxis = body.basis[(axis + 2) % 3]
            // Test the 2 cap centers plus the deepest rim point on each cap toward `-facing`.
            let radial = -facing + dir * (facing * dir).sum()
            let rLen = radial.norm
            let rimDir = rLen > 1e-9 ? radial / rLen : uAxis
            var sid = 0
            for sign in [-1.0, 1.0] {
                let cap = body.position + dir * (sign * halfLen)
                let rim = cap + rimDir * radius
                testPointAgainstTriangle(
                    rim, radius: 0,
                    pa: pa, pb: pb, pc: pc,
                    facing: facing, isSoft: isSoft,
                    skin: skin, maxPen: maxPen,
                    feature: sid, into: &hits
                )
                sid += 1
                // Also test 4 cardinal rim points when the cylinder cap sits nearly parallel to the face.
                if abs((facing * dir).sum()) > 0.7 {
                    for (cu, cv) in [(1.0, 0.0), (-1.0, 0.0), (0.0, 1.0), (0.0, -1.0)] {
                        let pt = cap + uAxis * (cu * radius) + vAxis * (cv * radius)
                        testPointAgainstTriangle(
                            pt, radius: 0,
                            pa: pa, pb: pb, pc: pc,
                            facing: facing, isSoft: isSoft,
                            skin: skin, maxPen: maxPen,
                            feature: sid, into: &hits
                        )
                        sid += 1
                    }
                }
            }

        case .hull(let hull):
            testHullAgainstTriangle(hull, part: 0, pa: pa, pb: pb, pc: pc, facing: facing, isSoft: isSoft,
                                    body: body, skin: skin, maxPen: maxPen, into: &hits)

        case .compound(let hulls):
            for (hi, hull) in hulls.enumerated() {
                testHullAgainstTriangle(hull, part: hi, pa: pa, pb: pb, pc: pc, facing: facing, isSoft: isSoft,
                                        body: body, skin: skin, maxPen: maxPen, into: &hits)
            }

        case .mesh:
            break
        }
        _ = (qa, priorRef, collider, h)
    }

    private static func testHullAgainstTriangle(
        _ hull: ConvexHull, part: Int,
        pa: D3, pb: D3, pc: D3,
        facing: D3, isSoft: Bool,
        body: RigidBody, skin: Double, maxPen: Double,
        into hits: inout [FaceHit]
    ) {
        let pos = body.position
        let basis = body.basis
        for (vi, lv) in hull.vertices.enumerated() {
            let wv = pos + basis.rotate(lv)
            testPointAgainstTriangle(
                wv, radius: 0,
                pa: pa, pb: pb, pc: pc,
                facing: facing, isSoft: isSoft,
                skin: skin, maxPen: maxPen,
                part: part, feature: vi, into: &hits
            )
        }
    }
}
