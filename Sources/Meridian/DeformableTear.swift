import Foundation

/// Active cloth topology after one or more deterministic vertex splits.
/// Built lazily only when a cloth tears (or when loading a saved torn state),
/// so intact deformables stay on `DeformableRig` directly with zero overhead.
struct DeformableTopology: Sendable {
    var particleCount: Int
    /// Original `DeformableRig` particle index for each particle (including duplicates).
    var origin: [Int32]
    var inverseMass: [Double]
    var triangles: [Int32]
    var stretch: [DeformableRig.Link]
    var bend: [DeformableRig.Link]
    var splits: [DeformableSplit]

    init(rig: DeformableRig) {
        particleCount = rig.count
        origin = (0..<rig.count).map(Int32.init)
        inverseMass = rig.inverseMass
        triangles = rig.triangles
        stretch = rig.stretch
        bend = rig.bend
        splits = []
    }

    static func pairKey(_ a: Int32, _ b: Int32) -> UInt64 {
        UInt64(min(a, b)) << 32 | UInt64(max(a, b))
    }

    private static func restArea(of tri: Int, rig: DeformableRig) -> Double {
        let base = tri * 3
        let a = rig.rest[Int(rig.triangles[base])]
        let b = rig.rest[Int(rig.triangles[base + 1])]
        let c = rig.rest[Int(rig.triangles[base + 2])]
        return (b - a).crossed(with: c - a).norm * 0.5
    }

    /// Reconstruct a torn topology from saved splits, returning `nil` on any
    /// out-of-range, unsorted, empty or non-separating split.
    static func replay(_ rig: DeformableRig, splits: [DeformableSplit]) -> DeformableTopology? {
        guard rig.kind == .cloth, rig.count + splits.count <= Deformable.maximumParticles else { return nil }
        let triCount = rig.triangles.count / 3
        var topo = DeformableTopology(rig: rig)
        var incidence = [[Int]](repeating: [], count: rig.count)
        incidence.reserveCapacity(rig.count + splits.count)
        for t in 0..<triCount {
            let base = t * 3
            incidence[Int(rig.triangles[base])].append(t)
            incidence[Int(rig.triangles[base + 1])].append(t)
            incidence[Int(rig.triangles[base + 2])].append(t)
        }
        for split in splits {
            let v = split.vertex
            guard v >= 0, v < topo.particleCount, !split.triangles.isEmpty else { return nil }
            let incident = incidence[v]
            guard split.triangles.count < incident.count else { return nil }
            var prev = -1
            var moving = Set<Int>()
            moving.reserveCapacity(split.triangles.count)
            for t in split.triangles {
                guard t > prev, t < triCount else { return nil }
                prev = t
                moving.insert(t)
            }
            var kept = [Int]()
            kept.reserveCapacity(incident.count - split.triangles.count)
            var matched = 0
            for t in incident {
                if moving.contains(t) { matched += 1 } else { kept.append(t) }
            }
            guard matched == split.triangles.count, !kept.isEmpty else { return nil }
            _ = topo.applySplit(vertex: v, moveTriangles: split.triangles, keepTriangles: kept, rig: rig)
            incidence[v] = kept
            incidence.append(split.triangles)
        }
        topo.rebuildLinks(rig: rig)
        return topo
    }

    /// Duplicate `vertex` into a new particle and reassign `moveTriangles` to it.
    /// Splits mass proportionally by rest triangle area so total mass is conserved.
    mutating func applySplit(vertex: Int, moveTriangles: [Int], keepTriangles: [Int], rig: DeformableRig) -> Int {
        let newIndex = particleCount
        particleCount += 1
        origin.append(origin[vertex])
        let oldMass = 1.0 / inverseMass[vertex]
        var keepArea = 0.0, moveArea = 0.0
        for t in keepTriangles { keepArea += Self.restArea(of: t, rig: rig) }
        for t in moveTriangles { moveArea += Self.restArea(of: t, rig: rig) }
        let totalArea = keepArea + moveArea
        let moveShare = totalArea > 1e-18 ? moveArea / totalArea : 0.5
        let keepMass = max(1e-9, oldMass * (1.0 - moveShare))
        let moveMass = max(1e-9, oldMass * moveShare)
        inverseMass[vertex] = 1.0 / keepMass
        inverseMass.append(1.0 / moveMass)
        let oldID = Int32(vertex), newID = Int32(newIndex)
        for t in moveTriangles {
            let base = t * 3
            if triangles[base] == oldID { triangles[base] = newID }
            if triangles[base + 1] == oldID { triangles[base + 1] = newID }
            if triangles[base + 2] == oldID { triangles[base + 2] = newID }
        }
        splits.append(DeformableSplit(vertex: vertex, triangles: moveTriangles))
        return newIndex
    }

    /// Rebuild `stretch` and `bend` deterministically in triangle index order.
    mutating func rebuildLinks(rig: DeformableRig) {
        var newStretch = [DeformableRig.Link]()
        var newBend = [DeformableRig.Link]()
        var edges = [UInt64: (corner: Int32, uses: Int)]()
        let rest = rig.rest
        for t in stride(from: 0, to: triangles.count, by: 3) {
            let i = triangles[t], j = triangles[t + 1], k = triangles[t + 2]
            for (u, v, w) in [(i, j, k), (j, k, i), (k, i, j)] {
                let key = Self.pairKey(u, v)
                if var edge = edges[key] {
                    if edge.uses == 1, edge.corner != w {
                        let aRest = rest[Int(origin[Int(edge.corner)])]
                        let bRest = rest[Int(origin[Int(w)])]
                        newBend.append(DeformableRig.Link(a: edge.corner, b: w, rest: (aRest - bRest).norm))
                    }
                    edge.uses += 1
                    edges[key] = edge
                } else {
                    edges[key] = (w, 1)
                    let aRest = rest[Int(origin[Int(u)])]
                    let bRest = rest[Int(origin[Int(v)])]
                    newStretch.append(DeformableRig.Link(a: u, b: v, rest: (aRest - bRest).norm))
                }
            }
        }
        stretch = newStretch
        bend = newBend
    }
}

extension DeformableSolver {
    /// Maximum cloth vertex splits performed in a single substep so rips
    /// propagate progressively and stay bounded in cost.
    static let maxSplitsPerSubstep = 16

    mutating func applyTearing(_ frame: inout DeformableFrame) {
        guard let limit = settings.tearStrain else { return }
        if rig.kind == .rope {
            tearRope(&frame, limit: limit)
        } else if rig.kind == .cloth {
            tearCloth(limit: limit)
        }
    }

    private mutating func tearRope(_ frame: inout DeformableFrame, limit: Double) {
        let count = stretch.count
        guard count > 0 else { return }
        var candidates = [(index: Int, strain: Double)]()
        for k in 0..<count {
            if !brokenStretch.isEmpty, brokenStretch[k] { continue }
            let link = stretch[k]
            guard link.rest > 1e-12 else { continue }
            let length = (x[Int(link.a)] - x[Int(link.b)]).norm
            let strain = (length - link.rest) / link.rest
            if strain > limit { candidates.append((k, strain)) }
        }
        guard !candidates.isEmpty else { return }
        candidates.sort { $0.strain > $1.strain || ($0.strain == $1.strain && $0.index < $1.index) }
        if brokenStretch.isEmpty {
            brokenStretch = [Bool](repeating: false, count: count)
            brokenBend = [Bool](repeating: false, count: bend.count)
        }
        for item in candidates {
            let k = item.index
            brokenStretch[k] = true
            if k < brokenBend.count { brokenBend[k] = true }
            if k > 0, k - 1 < brokenBend.count { brokenBend[k - 1] = true }
        }
        topologyChanged = true
        // Drop any span or tether that crosses a newly broken link.
        if !frame.spans.isEmpty {
            frame.spans.removeAll { span in
                (span.a..<span.b).contains { $0 < brokenStretch.count && brokenStretch[$0] }
            }
        }
        if !frame.tethers.isEmpty {
            func particle(of end: DeformableTether.End) -> Int {
                switch end {
                case .pin(let k): return frame.pins[k].particle
                case .attachment(let k): return frame.attachments[k].particle
                }
            }
            frame.tethers.removeAll { tether in
                let lo = min(particle(of: tether.a), particle(of: tether.b))
                let hi = max(particle(of: tether.a), particle(of: tether.b))
                return (lo..<hi).contains { $0 < brokenStretch.count && brokenStretch[$0] }
            }
            var stillCarried = [Bool](repeating: false, count: frame.attachments.count)
            for tether in frame.tethers {
                if case .attachment(let k) = tether.a { stillCarried[k] = true }
                if case .attachment(let k) = tether.b { stillCarried[k] = true }
            }
            for i in frame.attachments.indices where frame.attachments[i].carried && !stillCarried[i] {
                frame.attachments[i].carried = false
                let p = frame.attachments[i].particle
                if !frame.pins.contains(where: { $0.particle == p }) {
                    weight[p] = inverseMass[p]
                }
            }
        }
    }

    private mutating func tearCloth(limit: Double) {
        guard x.count < Deformable.maximumParticles else { return }
        var candidates = [(index: Int, strain: Double)]()
        for k in stretch.indices {
            let link = stretch[k]
            guard link.rest > 1e-12 else { continue }
            let length = (x[Int(link.a)] - x[Int(link.b)]).norm
            let strain = (length - link.rest) / link.rest
            if strain > limit { candidates.append((k, strain)) }
        }
        guard !candidates.isEmpty else { return }
        candidates.sort { $0.strain > $1.strain || ($0.strain == $1.strain && $0.index < $1.index) }

        // Track maximum incident edge strain per vertex to pick the higher-stress end.
        var peakStrain = [Double](repeating: 0, count: x.count)
        for item in candidates {
            let link = stretch[item.index]
            let a = Int(link.a), b = Int(link.b)
            if item.strain > peakStrain[a] { peakStrain[a] = item.strain }
            if item.strain > peakStrain[b] { peakStrain[b] = item.strain }
        }
        // Build sorted vertex-to-triangle incidence list.
        let triCount = triangles.count / 3
        var incidence = [[Int]](repeating: [], count: x.count)
        for t in 0..<triCount {
            let base = t * 3
            incidence[Int(triangles[base])].append(t)
            incidence[Int(triangles[base + 1])].append(t)
            incidence[Int(triangles[base + 2])].append(t)
        }

        // Preserve any existing plastic rest lengths before topology rebuild.
        var savedStretch = [UInt64: Double](), savedStretchOrigin = [UInt64: Double]()
        var savedBend = [UInt64: Double](), savedBendOrigin = [UInt64: Double]()
        let keepPlastic = plasticActive
        if keepPlastic {
            let origin = topology?.origin ?? (0..<rig.count).map(Int32.init)
            for link in stretch {
                savedStretch[DeformableTopology.pairKey(link.a, link.b)] = link.rest
                savedStretchOrigin[DeformableTopology.pairKey(origin[Int(link.a)], origin[Int(link.b)])] = link.rest
            }
            for link in bend {
                savedBend[DeformableTopology.pairKey(link.a, link.b)] = link.rest
                savedBendOrigin[DeformableTopology.pairKey(origin[Int(link.a)], origin[Int(link.b)])] = link.rest
            }
        }

        var topo = topology ?? DeformableTopology(rig: rig)
        var splitVertices = Set<Int>()
        var performed = 0

        for item in candidates {
            if performed >= Self.maxSplitsPerSubstep || topo.particleCount >= Deformable.maximumParticles { break }
            let link = stretch[item.index]
            let u = Int(link.a), v = Int(link.b)
            if splitVertices.contains(u) || splitVertices.contains(v) { continue }
            // Prefer splitting an unpinned vertex; tie-break by peak strain then smaller index.
            let uFree = weight[u] > 0, vFree = weight[v] > 0
            let firstU: Bool
            if uFree != vFree {
                firstU = uFree
            } else if peakStrain[u] != peakStrain[v] {
                firstU = peakStrain[u] > peakStrain[v]
            } else {
                firstU = u < v
            }
            let order = firstU ? [(u, v), (v, u)] : [(v, u), (u, v)]
            var applied = false
            for (vertex, other) in order {
                let incident = incidence[vertex]
                guard incident.count >= 2 else { continue }
                let anchor = x[vertex]
                let normal = x[other] - anchor
                guard (normal * normal).sum() > 1e-18 else { continue }
                var keep = [Int](), move = [Int]()
                for t in incident {
                    let base = t * 3
                    let p0 = x[Int(topo.triangles[base])]
                    let p1 = x[Int(topo.triangles[base + 1])]
                    let p2 = x[Int(topo.triangles[base + 2])]
                    let centroid = (p0 + p1 + p2) * (1.0 / 3.0)
                    let side = ((centroid - anchor) * normal).sum()
                    if side >= 0 { move.append(t) } else { keep.append(t) }
                }
                guard !keep.isEmpty, !move.isEmpty else { continue }
                let newIndex = topo.applySplit(vertex: vertex, moveTriangles: move, keepTriangles: keep, rig: rig)
                incidence[vertex] = keep
                incidence.append(move)
                x.append(x[vertex])
                vAppend(from: vertex)
                if weight[vertex] > 0 { weight[vertex] = topo.inverseMass[vertex] }
                weight.append(topo.inverseMass[newIndex])
                peakStrain.append(peakStrain[vertex])
                splitVertices.insert(vertex)
                splitVertices.insert(newIndex)
                performed += 1
                applied = true
                break
            }
            _ = applied
        }
        guard performed > 0 else { return }
        topo.rebuildLinks(rig: rig)
        triangles = topo.triangles
        inverseMass = topo.inverseMass
        var rebuiltStretch = topo.stretch
        var rebuiltBend = topo.bend
        if keepPlastic {
            let origin = topo.origin
            for i in rebuiltStretch.indices {
                let a = rebuiltStretch[i].a, b = rebuiltStretch[i].b
                let key = DeformableTopology.pairKey(a, b)
                let oKey = DeformableTopology.pairKey(origin[Int(a)], origin[Int(b)])
                if let prev = savedStretch[key] ?? savedStretchOrigin[oKey] {
                    rebuiltStretch[i].rest = prev
                }
            }
            for i in rebuiltBend.indices {
                let a = rebuiltBend[i].a, b = rebuiltBend[i].b
                let key = DeformableTopology.pairKey(a, b)
                let oKey = DeformableTopology.pairKey(origin[Int(a)], origin[Int(b)])
                if let prev = savedBend[key] ?? savedBendOrigin[oKey] {
                    rebuiltBend[i].rest = prev
                }
            }
        }
        stretch = rebuiltStretch
        bend = rebuiltBend
        topology = topo
        topologyChanged = true
    }

    private mutating func vAppend(from vertex: Int) {
        v.append(v[vertex])
        prior.append(prior[vertex])
        touched.append(touched[vertex])
        if !floor.isEmpty { floor.append(floor[vertex]) }
        if !began.isEmpty { began.append(began[vertex]) }
        if !held.isEmpty { held.append(-1) }
    }
}
