import Foundation

extension SculptSession {
    private struct ClothConstraint {
        let a, b: Int
        let rest: Float
    }

    /// Local deterministic Jacobi XPBD cloth solver for one dab of `SculptBrush.cloth`.
    /// Combines damped drag/pinch/normal displacement with edge-stretch and opposite-vertex
    /// dihedral bending relaxation inside a padded brush region. Boundary vertices outside the
    /// brush radius and masked vertices are pinned (`invMass == 0`).
    func applyCloth(_ reach: Reach, _ frame: SculptFrame) {
        guard frame.strength > 0, frame.radius > 0 else { return }
        let here = sculpt.view
        let restView = (!sculpt.isDynamicTopology && start.vertexSlotCount == sculpt.vertexSlotCount) ? start.view : here
        let groups = sculpt.groups
        let kernel = SculptKernel(stroke, frame, share: share)
        let falloff = stroke.stroke.profile
        let hardness = stroke.stroke.hardness
        let gate = self.gate
        let sign: Float = stroke.invert ? -1 : 1
        let pinchAmount = stroke.pinch ?? 0.35
        let pace = min(Float(1), share * 2)
        let snap = here.positionSnap
        let maxDrive = 0.45 * frame.radius
        let maxTotal = 0.75 * frame.radius

        var globals: [Int] = []
        var invMass: [Float] = []
        var origPos: [V3] = []
        var restPos: [V3] = []
        var drive: [V3] = []
        var globalToLocal: [Int: Int] = [:]

        // Pages are sorted ascending, so local vertex indices are assigned in deterministic global order.
        for (slot, p) in reach.pages.enumerated() {
            let copyList = reach.copies[reach.start[slot]..<reach.start[slot + 1]]
            for v in here.range(p) where here.isAlive(v) {
                let raw = here.vertex(v)
                let free = 1 - raw.w
                var weight: Float = 0
                var disp = V3.zero
                let allowed = free > 0
                    && (gate.marks == nil || gate.marks![v] == gate.tick)
                    && (!gate.holdBorders || !here.isBorder(v))
                    && (gate.open == nil || here.belongs(v, among: gate.open!, groups))
                if allowed {
                    let rel = raw.xyz - pivot
                    var sum = SculptSum(snap: snap)
                    var squares = 0.0
                    var cubes = 0.0
                    for c in copyList {
                        let copy = copies[c]
                        let q = copy.inverse(rel) - frame.center
                        let rawW = kernel.weight(q, falloff, hardness)
                        guard rawW > 0 else { continue }
                        let n = copy.inverse(here.normal(v))
                        var w = rawW * free
                        if gate.frontOnly { w *= SculptKernel.ramp(dot(n, frame.normal) / 0.35) }
                        if let homes = gate.homeGroups, !here.belongs(v, to: homes[c], groups) { continue }
                        guard w > 0 else { continue }
                        let tangentQ = q - frame.normal * dot(q, frame.normal)
                        let dragVec = frame.travel * (w * frame.strength)
                        let pinchScale = -sign * pinchAmount * w * frame.strength * pace
                        let pinchVec = tangentQ * pinchScale
                        let pushScale = sign * 0.12 * frame.radius * w * frame.strength * pace
                        let pushVec = frame.normal * pushScale
                        let localU = dragVec + pinchVec + pushVec
                        let worldU = copy.direction(localU)
                        let w2 = Double(w) * Double(w)
                        sum.add(worldU * (w * w))
                        squares += SculptKernel.snapped(w2)
                        cubes += SculptKernel.snapped(w2 * Double(w))
                    }
                    if squares > 0 {
                        weight = min(1, max(0, Float(cubes / squares)))
                        disp = V3(sum.total / squares)
                        let dLen = length(disp)
                        if !dLen.isFinite || dLen <= 0 {
                            disp = .zero
                        } else if dLen > maxDrive {
                            disp *= maxDrive / dLen
                        }
                    }
                }
                let idx = globals.count
                globalToLocal[v] = idx
                globals.append(v)
                invMass.append(weight)
                origPos.append(raw.xyz)
                restPos.append(restView.isAlive(v) ? restView.position(v) : raw.xyz)
                drive.append(disp)
            }
        }

        let hasFree = invMass.contains { $0 > 0 }
        guard hasFree else { return }

        // Ensure every 1-ring and opposite-face neighbor of a free vertex is present (pinned if outside).
        var extraGlobals: [Int] = []
        var extraSeen: Set<Int> = []
        func registerExtra(_ u: Int) {
            if globalToLocal[u] == nil && here.isAlive(u) && extraSeen.insert(u).inserted {
                extraGlobals.append(u)
            }
        }
        let initialCount = globals.count
        for i in 0..<initialCount where invMass[i] > 0 {
            let v = globals[i]
            here.forEachNeighbor(v) { u32, f32 in
                registerExtra(Int(u32))
                let f = Int(f32)
                if f >= 0 {
                    if let dv = here.dynamic {
                        let t = dv.tri(f)
                        if t.x >= 0 {
                            registerExtra(Int(t.x)); registerExtra(Int(t.y)); registerExtra(Int(t.z))
                        }
                    } else {
                        let c = here.faces[f]
                        registerExtra(Int(c.x)); registerExtra(Int(c.y)); registerExtra(Int(c.z))
                        if c.w >= 0 { registerExtra(Int(c.w)) }
                    }
                }
            }
        }
        extraGlobals.sort()
        for v in extraGlobals {
            globalToLocal[v] = globals.count
            globals.append(v)
            invMass.append(0)
            let p = here.position(v)
            origPos.append(p)
            restPos.append(restView.isAlive(v) ? restView.position(v) : p)
            drive.append(.zero)
        }

        @inline(__always) func edgeKey(_ a: Int, _ b: Int) -> UInt64 {
            let lo = UInt64(min(a, b)), hi = UInt64(max(a, b))
            return (lo << 32) | hi
        }
        /// Returns the opposite vertex adjacent to `a` and opposite vertex adjacent to `b` in `faceIndex`.
        /// For a triangle both equal the single third vertex; for a quad they are the two corners on the opposite edge,
        /// keeping bend constraints strictly invariant under face winding and mirror symmetry.
        func oppositeCorners(in faceIndex: Int, a: Int, b: Int) -> (Int, Int)? {
            if let dv = here.dynamic {
                let t = dv.tri(faceIndex)
                guard t.x >= 0 else { return nil }
                for k in 0..<3 {
                    let v = Int(t[k])
                    if v != a && v != b { return (v, v) }
                }
                return nil
            }
            let c = here.faces[faceIndex]
            let count = c.w < 0 ? 3 : 4
            var ia = -1, ib = -1
            for k in 0..<count {
                let v = Int(c[k])
                if v == a { ia = k } else if v == b { ib = k }
            }
            guard ia >= 0, ib >= 0 else { return nil }
            if count == 3 {
                let ic = 3 - ia - ib
                let vc = Int(c[ic])
                return (vc, vc)
            }
            let oa = (ia + 1) % 4 == ib ? Int(c[(ia + 3) % 4]) : Int(c[(ia + 1) % 4])
            let ob = (ib + 1) % 4 == ia ? Int(c[(ib + 3) % 4]) : Int(c[(ib + 1) % 4])
            return (oa, ob)
        }

        var stretchSet: Set<UInt64> = []
        var bendSet: Set<UInt64> = []
        var stretchKeys: [UInt64] = []
        var bendKeys: [UInt64] = []
        var edgeFaces: [UInt64: (Int, Int)] = [:]
        func recordEdgeFace(_ ek: UInt64, _ f: Int) {
            guard f >= 0 else { return }
            if let existing = edgeFaces[ek] {
                if existing.0 != f && existing.1 < 0 { edgeFaces[ek] = (existing.0, f) }
            } else {
                edgeFaces[ek] = (f, -1)
            }
        }
        var ringBuf: [(Int, Int)] = []
        for i in 0..<initialCount where invMass[i] > 0 {
            let v = globals[i]
            ringBuf.removeAll(keepingCapacity: true)
            here.forEachNeighbor(v) { u32, f32 in ringBuf.append((Int(u32), Int(f32))) }
            let rc = ringBuf.count
            let isOpen = rc > 0 && ringBuf[rc - 1].1 < 0
            for k in 0..<rc {
                let (u, fAfter) = ringBuf[k]
                let fBefore = k > 0 ? ringBuf[k - 1].1 : (isOpen ? -1 : (rc > 0 ? ringBuf[rc - 1].1 : -1))
                guard let j = globalToLocal[u], i != j else { continue }
                let ek = edgeKey(i, j)
                if stretchSet.insert(ek).inserted { stretchKeys.append(ek) }
                recordEdgeFace(ek, fAfter)
                recordEdgeFace(ek, fBefore)
            }
        }
        stretchKeys.sort()
        var stretch: [ClothConstraint] = []
        stretch.reserveCapacity(stretchKeys.count)
        for ek in stretchKeys {
            let i = Int(ek >> 32), j = Int(ek & 0xffff_ffff)
            let restLen = length(restPos[j] - restPos[i])
            if restLen > 1e-8 && restLen.isFinite {
                stretch.append(ClothConstraint(a: i, b: j, rest: restLen))
            }
            if let pair = edgeFaces[ek], pair.1 >= 0 {
                let ga = globals[i], gb = globals[j]
                if let c0 = oppositeCorners(in: pair.0, a: ga, b: gb),
                   let c1 = oppositeCorners(in: pair.1, a: ga, b: gb) {
                    let candidates = c0.0 == c0.1 && c1.0 == c1.1 ? [(c0.0, c1.0)] : [(c0.0, c1.0), (c0.1, c1.1)]
                    for (oc, od) in candidates where oc != od {
                        if let lc = globalToLocal[oc], let ld = globalToLocal[od],
                           (invMass[lc] > 0 || invMass[ld] > 0) {
                            let bk = edgeKey(lc, ld)
                            if !stretchSet.contains(bk) && bendSet.insert(bk).inserted {
                                bendKeys.append(bk)
                            }
                        }
                    }
                }
            }
        }
        bendKeys.sort()
        var bend: [ClothConstraint] = []
        bend.reserveCapacity(bendKeys.count)
        for bk in bendKeys {
            let i = Int(bk >> 32), j = Int(bk & 0xffff_ffff)
            let restLen = length(restPos[j] - restPos[i])
            if restLen > 1e-8 && restLen.isFinite {
                bend.append(ClothConstraint(a: i, b: j, rest: restLen))
            }
        }

        let total = globals.count
        var pos = origPos
        for i in 0..<total where invMass[i] > 0 {
            pos[i] = origPos[i] + drive[i]
        }

        // Damped Jacobi XPBD iterations with snapped order-free accumulation.
        let iterations = 6
        let stretchCompliance: Float = 0.015
        let bendCompliance: Float = 0.45
        let omega: Float = 0.65
        var sums = [SculptSum](repeating: SculptSum(snap: snap), count: total)
        var counts = [Int](repeating: 0, count: total)

        for _ in 0..<iterations {
            for i in 0..<total {
                sums[i] = SculptSum(snap: snap)
                counts[i] = 0
            }
            for c in stretch {
                let wa = invMass[c.a], wb = invMass[c.b]
                let wSum = wa + wb
                guard wSum > 0 else { continue }
                let d = pos[c.b] - pos[c.a]
                let len = length(d)
                guard len > 1e-8 && len.isFinite else { continue }
                let lambda = -(len - c.rest) / (wSum + stretchCompliance)
                let corr = d * (lambda / len)
                if wa > 0 {
                    sums[c.a].add(corr * -wa)
                    counts[c.a] += 1
                }
                if wb > 0 {
                    sums[c.b].add(corr * wb)
                    counts[c.b] += 1
                }
            }
            for c in bend {
                let wa = invMass[c.a], wb = invMass[c.b]
                let wSum = wa + wb
                guard wSum > 0 else { continue }
                let d = pos[c.b] - pos[c.a]
                let len = length(d)
                guard len > 1e-8 && len.isFinite else { continue }
                let lambda = -(len - c.rest) / (wSum + bendCompliance)
                let corr = d * (lambda / len)
                if wa > 0 {
                    sums[c.a].add(corr * -wa)
                    counts[c.a] += 1
                }
                if wb > 0 {
                    sums[c.b].add(corr * wb)
                    counts[c.b] += 1
                }
            }
            for i in 0..<total where invMass[i] > 0 && counts[i] > 0 {
                let step = V3(sums[i].total) * (omega / Float(counts[i]))
                let next = pos[i] + step
                if PolyBuilder.valid(next) { pos[i] = next }
            }
        }

        let out = scratch.reserve(reach.pages.count)
        var changed = [Bool](repeating: false, count: reach.pages.count)
        for (slot, p) in reach.pages.enumerated() {
            let target = out + slot * 256
            var any = false
            for v in here.range(p) {
                let now = here.vertex(v)
                guard let idx = globalToLocal[v], invMass[idx] > 0 else {
                    target[v & 255] = now
                    continue
                }
                var finalPos = pos[idx]
                if !PolyBuilder.valid(finalPos) { finalPos = now.xyz }
                let delta = finalPos - now.xyz
                let dLen = length(delta)
                if !dLen.isFinite {
                    finalPos = now.xyz
                } else if dLen > maxTotal {
                    finalPos = now.xyz + delta * (maxTotal / dLen)
                }
                let next = V4(finalPos, now.w)
                target[v & 255] = next
                if next != now { any = true }
            }
            changed[slot] = any
        }
        commit(reach.pages, changed)
    }
}
