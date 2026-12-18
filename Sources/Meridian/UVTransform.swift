import Foundation

extension PolyMesh {
    /// Signed texture area of a face by the shoelace formula, so n-gons need no triangulation.
    func uvArea(_ f: Int) -> Double {
        var sum = 0.0
        for h in face(f) {
            let a = uvs[h], b = uvs[next(h)]
            sum += Double(a.x) * Double(b.y) - Double(b.x) * Double(a.y)
        }
        return sum / 2
    }

    /// Bounds of the chosen corners' texture coordinates; nil when none is chosen.
    func uvBounds(_ chosen: [Bool]) -> (low: V2, high: V2)? {
        var low = V2(repeating: .infinity), high = -low
        for h in chosen.indices where chosen[h] {
            low = pointwiseMin(low, uvs[h])
            high = pointwiseMax(high, uvs[h])
        }
        return low.x <= high.x ? (low, high) : nil
    }

    /// Move, scale, rotate or mirror the chosen corners, about one pivot or each island's own.
    func transformingUV(_ chosen: [Bool], _ edit: PolyEdit) throws -> PolyMesh {
        guard chosen.contains(true) else { throw ModelingError("uvTransform selects no texture coordinates") }
        let scale = edit.uv.uvScale ?? V2(repeating: 1), offset = edit.uv.uvOffset ?? .zero
        let angle = edit.uv.uvRotation ?? 0, c = cosf(angle), s = sinf(angle)
        var pivots: [V2] = [], owner = [Int](repeating: 0, count: cornerCount)
        if edit.mode == "islands" {
            let (island, count) = uvIslands()
            var low = [V2](repeating: V2(repeating: .infinity), count: count), high = low.map { -$0 }
            for h in chosen.indices where chosen[h] {
                let i = island[cornerFaces[h]]
                owner[h] = i
                low[i] = pointwiseMin(low[i], uvs[h])
                high[i] = pointwiseMax(high[i], uvs[h])
            }
            pivots = (0..<count).map { edit.uv.uvPivot ?? (low[$0] + high[$0]) * 0.5 }
        } else {
            let box = uvBounds(chosen)!
            pivots = [edit.uv.uvPivot ?? (box.low + box.high) * 0.5]
        }
        var out = uvs
        for h in chosen.indices where chosen[h] {
            let pivot = pivots[owner[h]], d = (uvs[h] - pivot) * scale
            out[h] = V2(d.x * c - d.y * s, d.x * s + d.y * c) + pivot + offset
        }
        return try withUVs(out)
    }

    /// Put the chosen corners on one vertical (`u`) or horizontal (`v`) line through their
    /// mean; `auto` straightens whichever way they already spread less.
    func aligningUV(_ chosen: [Bool], mode: String) throws -> PolyMesh {
        guard let box = uvBounds(chosen) else { throw ModelingError("uvAlign selects no texture coordinates") }
        let axis = mode == "u" ? 0 : mode == "v" ? 1 : (box.high.x - box.low.x <= box.high.y - box.low.y ? 0 : 1)
        var sum = 0.0, count = 0
        for h in chosen.indices where chosen[h] {
            sum += Double(uvs[h][axis])
            count += 1
        }
        var out = uvs
        for h in chosen.indices where chosen[h] { out[h][axis] = Float(sum / Double(count)) }
        return try withUVs(out)
    }

    /// Join corners: each chosen vertex's corners meet at their mean (`vertices`), or every
    /// chosen corner meets at one point (`point`).
    func weldingUV(_ chosen: [Bool], mode: String) throws -> PolyMesh {
        guard chosen.contains(true) else { throw ModelingError("uvWeld selects no texture coordinates") }
        var sums = [D2](repeating: .zero, count: mode == "point" ? 1 : vertexCount), counts = [Int](repeating: 0, count: sums.count)
        func slot(_ h: Int) -> Int { mode == "point" ? 0 : corners[h] }
        for h in chosen.indices where chosen[h] {
            sums[slot(h)] += D2(Double(uvs[h].x), Double(uvs[h].y))
            counts[slot(h)] += 1
        }
        var out = uvs
        for h in chosen.indices where chosen[h] {
            let mean = sums[slot(h)] / Double(counts[slot(h)])
            out[h] = V2(Float(mean.x), Float(mean.y))
        }
        return try withUVs(out)
    }

    /// Separate the chosen faces from their island: their corners alone move, by `offset`
    /// or to just beside the islands they came from.
    func splittingUV(_ faces: [Bool], offset given: V2?) throws -> PolyMesh {
        var chosen = [Bool](repeating: false, count: cornerCount)
        for f in 0..<faceCount where faces[f] { for h in face(f) { chosen[h] = true } }
        guard let box = uvBounds(chosen) else { throw ModelingError("uvSplit needs faces to separate") }
        var offset = given ?? .zero
        if given == nil {
            let (island, _) = uvIslands()
            var touched = Set<Int>()
            for f in 0..<faceCount where faces[f] { touched.insert(island[f]) }
            let home = corners.indices.map { touched.contains(island[cornerFaces[$0]]) }
            let around = uvBounds(home)!
            offset = V2(around.high.x - box.low.x + max(1.0 / 64, (box.high.x - box.low.x) / 16), 0)
        }
        var out = uvs
        for h in chosen.indices where chosen[h] { out[h] += offset }
        return try withUVs(out)
    }

    /// Close seams along the chosen edges. `island` moves the smaller island of each pair
    /// rigidly onto the larger (mirrored if the two are wound oppositely), then joins the
    /// edge's corners exactly; `average` moves both sides to their midpoints.
    func stitchingUV(_ chosen: [Bool], mode: String) throws -> PolyMesh {
        struct Pair { let moving, staying: Int }
        var pairs: [(a: Int, b: Int, matches: [Pair])] = []
        let (island, count) = uvIslands()
        for e in 0..<edgeCount where chosen[e] {
            let h = edgeCorners[e], t = twins[h]
            guard t >= 0, !uvContinuous(h) else { continue }
            let matches = [Pair(moving: next(t), staying: h), Pair(moving: t, staying: next(h))]
            let a = island[cornerFaces[h]], b = island[cornerFaces[t]]
            if let i = pairs.firstIndex(where: { $0.a == a && $0.b == b }) { pairs[i].matches += matches }
            else if let i = pairs.firstIndex(where: { $0.a == b && $0.b == a }) {
                pairs[i].matches += matches.map { Pair(moving: $0.staying, staying: $0.moving) }
            } else { pairs.append((a, b, matches)) }
        }
        guard !pairs.isEmpty else { throw ModelingError("uvStitch needs seam edges whose two sides differ in texture coordinates") }
        let shell = shells(), shellCount = (shell.max() ?? -1) + 1
        var closedShell = [Bool](repeating: true, count: shellCount)
        for h in corners.indices where twins[h] < 0 { closedShell[shell[cornerFaces[h]]] = false }
        var closedSets = MeshRepairSets(count: cornerCount)
        for v in 0..<vertexCount {
            var first: [SIMD2<UInt32>: Int] = [:]
            for h in outgoing(v) {
                let key = SIMD2((uvs[h].x + 0).bitPattern, (uvs[h].y + 0).bitPattern)
                if let other = first[key] { closedSets.union(h, other) } else { first[key] = h }
            }
        }
        var touchedShell = [Bool](repeating: false, count: shellCount)
        for e in 0..<edgeCount {
            let h = edgeCorners[e], t = twins[h]
            guard t >= 0 else { continue }
            if chosen[e] || uvContinuous(h) {
                closedSets.union(h, next(t))
                closedSets.union(next(h), t)
                if chosen[e] && !uvContinuous(h) { touchedShell[shell[cornerFaces[h]]] = true }
            }
        }
        var openSeams = [Int](repeating: 0, count: shellCount)
        for e in 0..<edgeCount {
            let h = edgeCorners[e], t = twins[h]
            guard t >= 0 else { continue }
            if closedSets.find(h) != closedSets.find(next(t)) || closedSets.find(next(h)) != closedSets.find(t) {
                openSeams[shell[cornerFaces[h]]] += 1
            }
        }
        for s in 0..<shellCount where closedShell[s] && touchedShell[s] && openSeams[s] == 0 {
            throw ModelingError("uvStitch cannot close shell \(s): a closed shell must keep one seam chain")
        }
        var out = uvs
        var faces = [Int](repeating: 0, count: count), sign = [Double](repeating: 0, count: count)
        for f in 0..<faceCount {
            faces[island[f]] += 1
            sign[island[f]] += uvArea(f)
        }
        var group = Array(0..<count)
        func root(_ i: Int) -> Int {
            var i = i
            while group[i] != i { i = group[i] }
            return i
        }
        func weld(_ corner: Int, to target: V2) {
            let key = out[corner]
            for h in vertexFan(corners[corner]) where out[h] == key { out[h] = target }
        }
        for pair in pairs {
            let ra = root(pair.a), rb = root(pair.b)
            if mode == "average" || ra == rb {
                for m in pair.matches {
                    let middle = (out[m.moving] + out[m.staying]) * 0.5
                    weld(m.moving, to: middle)
                    weld(m.staying, to: middle)
                }
                continue
            }
            // The smaller side moves; on a tie the later island does.
            let size = { (r: Int) in (0..<count).filter { root($0) == r }.reduce(0) { $0 + faces[$1] } }
            let flip = size(rb) < size(ra) || (size(rb) == size(ra) && rb > ra)
            let (movingRoot, matches) = flip ? (rb, pair.matches) : (ra, pair.matches.map { Pair(moving: $0.staying, staying: $0.moving) })
            let mirrored = (sign[pair.a] < 0) != (sign[pair.b] < 0)
            let source = matches.map { D2(Double(out[$0.moving].x), Double(out[$0.moving].y) * (mirrored ? -1 : 1)) }
            let target = matches.map { D2(Double(out[$0.staying].x), Double(out[$0.staying].y)) }
            let fit = UVSimilarity(from: source, to: target)
            for h in corners.indices where root(island[cornerFaces[h]]) == movingRoot {
                let p = D2(Double(out[h].x), Double(out[h].y) * (mirrored ? -1 : 1)), q = fit.apply(p)
                out[h] = V2(Float(q.x), Float(q.y))
            }
            for m in matches { weld(m.moving, to: out[m.staying]) }
            group[movingRoot] = flip ? ra : rb
        }
        let result = try withUVs(out)
        let (afterIsland, afterCount) = result.uvIslands()
        var signed = [Double](repeating: 0, count: afterCount)
        var afterUnsigned = [Double](repeating: 0, count: afterCount)
        var beforeUnsigned = [Double](repeating: 0, count: afterCount)
        var hit = [Bool](repeating: false, count: afterCount)
        var ownerShell = [Int](repeating: 0, count: afterCount)
        for f in 0..<faceCount {
            let k = afterIsland[f]
            let area = result.uvArea(f)
            signed[k] += area
            afterUnsigned[k] += abs(area)
            beforeUnsigned[k] += abs(uvArea(f))
            ownerShell[k] = shell[f]
        }
        for e in 0..<edgeCount where chosen[e] {
            let h = edgeCorners[e], t = twins[h]
            guard t >= 0, !uvContinuous(h) else { continue }
            hit[afterIsland[cornerFaces[h]]] = true
            hit[afterIsland[cornerFaces[t]]] = true
        }
        for k in 0..<afterCount where hit[k] && beforeUnsigned[k] > 0 {
            guard abs(signed[k]) > 1e-4 * max(beforeUnsigned[k], afterUnsigned[k]) else {
                let s = ownerShell[k]
                if closedShell[s] {
                    throw ModelingError("uvStitch cannot close shell \(s): a closed shell must keep one seam chain")
                }
                throw ModelingError("uvStitch would collapse shell \(s) to zero texture area; leave one seam chain open")
            }
        }
        return result
    }

    /// Every corner of a vertex, in fan order.
    func vertexFan(_ v: Int) -> [Int] { outgoing(v) }

    /// Scale whole islands about their centers so the chosen faces in each have `amount`
    /// texels per meter on a texture `resolution` wide.
    func densityUV(_ faces: [Bool], _ edit: PolyEdit) throws -> PolyMesh {
        let target = Double(edit.amount!), resolution = Double(edit.modifier.resolution ?? 1024)
        let (island, count) = uvIslands()
        var texture = [Double](repeating: 0, count: count), surface = texture
        for f in 0..<faceCount where faces[f] {
            texture[island[f]] += abs(uvArea(f))
            surface[island[f]] += Double(faceArea(f))
        }
        guard surface.contains(where: { $0 > 0 }) else { throw ModelingError("uvDensity needs faces with area") }
        var factor = [Double](repeating: 1, count: count)
        for i in 0..<count where surface[i] > 0 {
            guard texture[i] > 0 else { throw ModelingError("Island \(i) has no texture area. Unwrap or project it first.") }
            factor[i] = target / (resolution * (texture[i] / surface[i]).squareRoot())
        }
        var low = [V2](repeating: V2(repeating: .infinity), count: count), high = low.map { -$0 }
        for h in corners.indices {
            let i = island[cornerFaces[h]]
            low[i] = pointwiseMin(low[i], uvs[h])
            high[i] = pointwiseMax(high[i], uvs[h])
        }
        var out = uvs
        for h in corners.indices {
            let i = island[cornerFaces[h]], center = (low[i] + high[i]) * 0.5
            out[h] = center + (uvs[h] - center) * Float(factor[i])
        }
        return try withUVs(out)
    }
}

/// The least squares similarity, a turn and a uniform scale then a shift, that
/// carries one set of points onto another, as complex multiplication.
struct UVSimilarity {
    var turn = D2(1, 0), shift = D2.zero

    init(from source: [D2], to target: [D2]) {
        let n = Double(source.count)
        let a = source.reduce(D2.zero, +) / n, b = target.reduce(D2.zero, +) / n
        var cross = D2.zero, norm = 0.0
        for (p, q) in zip(source, target) {
            let x = p - a, y = q - b
            // conj(x) * y
            cross += D2(x.x * y.x + x.y * y.y, x.x * y.y - x.y * y.x)
            norm += (x * x).sum()
        }
        if norm > 1e-30 { turn = cross / norm }
        shift = b - D2(turn.x * a.x - turn.y * a.y, turn.x * a.y + turn.y * a.x)
    }

    /// The best turn and shift, with the scale set to `scale` instead of fitted.
    init(from source: [D2], to target: [D2], scale: Double) {
        self.init(from: source, to: target)
        let length = (turn * turn).sum().squareRoot()
        turn = length > 1e-30 ? turn * (scale / length) : D2(scale, 0)
        let n = Double(source.count)
        let a = source.reduce(D2.zero, +) / n, b = target.reduce(D2.zero, +) / n
        shift = b - D2(turn.x * a.x - turn.y * a.y, turn.x * a.y + turn.y * a.x)
    }

    func apply(_ p: D2) -> D2 { D2(turn.x * p.x - turn.y * p.y, turn.x * p.y + turn.y * p.x) + shift }
}
