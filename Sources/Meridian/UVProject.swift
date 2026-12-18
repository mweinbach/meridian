import Foundation

/// Two directions spanning a projection plane: `right` across the picture and `up` along it.
struct UVFrame {
    let right, up, forward: D3

    /// The view along `-normal`, with `up` running up the picture.
    init(normal n: D3, up given: D3? = nil) {
        let n = n / (n * n).sum().squareRoot()
        var up = given ?? (abs(n.y) > 0.99 ? D3(0, 0, n.y > 0 ? -1 : 1) : D3(0, 1, 0))
        up -= n * (up * n).sum()
        if (up * up).sum() < 1e-12 { up = abs(n.x) < 0.9 ? D3(1, 0, 0) : D3(0, 0, 1); up -= n * (up * n).sum() }
        up /= (up * up).sum().squareRoot()
        right = D3(up.y * n.z - up.z * n.y, up.z * n.x - up.x * n.z, up.x * n.y - up.y * n.x)
        self.up = up
        forward = n
    }

    /// Picture coordinates with y up; texture v is its negative.
    func flat(_ p: D3) -> D2 { D2((p * right).sum(), (p * up).sum()) }
}

extension PolyMesh {
    func d3(_ v: Int) -> D3 { D3(positions[v]) }

    /// Project texture coordinates onto the chosen faces. Each mode writes one coordinate
    /// per corner in meters, with y up the picture, then fits the result into the unit
    /// square unless `fit` is false. Faces left out keep their coordinates.
    func projectingUV(_ faces: [Bool], _ edit: PolyEdit) throws -> PolyMesh {
        let chosen = (0..<faceCount).filter { faces[$0] }
        guard !chosen.isEmpty else { throw ModelingError("uvProject selects no faces") }
        var flat = [D2?](repeating: nil, count: cornerCount)
        let mode = edit.mode ?? "planar"
        var low = D3(repeating: .infinity), high = -low, mean = D3.zero
        for f in chosen {
            mean += D3(faceArea(vector: f))
            for h in face(f) {
                low = pointwiseMin(low, d3(corners[h]))
                high = pointwiseMax(high, d3(corners[h]))
            }
        }
        let center = edit.pivot.map(D3.init) ?? (low + high) / 2
        let axisIndex = ["x", "y", "z"].firstIndex(of: edit.axis ?? "y")!
        var axis = D3.zero
        axis[axisIndex] = 1
        switch mode {
        case "planar":
            if (mean * mean).sum() < 1e-24 { mean = D3(0, 0, 1) }
            let frame = UVFrame(normal: edit.normal.map(D3.init) ?? mean, up: edit.uv.up.map(D3.init))
            for f in chosen { for h in face(f) { flat[h] = frame.flat(d3(corners[h])) } }
        case "box":
            for f in chosen {
                let n = faceNormal(f), k = abs(n.x) >= abs(n.y) && abs(n.x) >= abs(n.z) ? 0 : abs(n.y) >= abs(n.z) ? 1 : 2
                var side = D3.zero
                side[k] = n[k] < 0 ? -1 : 1
                let frame = UVFrame(normal: side)
                for h in face(f) { flat[h] = frame.flat(d3(corners[h])) }
            }
        case "cylinder", "sphere":
            // Front and right of a right-handed frame about the axis: the seam falls behind.
            let front = axisIndex == 2 ? D3(0, 1, 0) : D3(0, 0, 1)
            let right = D3(axis.y * front.z - axis.z * front.y, axis.z * front.x - axis.x * front.z, axis.x * front.y - axis.y * front.x)
            var radius = 0.0, count = 0
            for f in chosen {
                for h in face(f) {
                    let p = d3(corners[h]) - center
                    let across = p - axis * (p * axis).sum()
                    radius += mode == "sphere" ? (p * p).sum().squareRoot() : (across * across).sum().squareRoot()
                    count += 1
                }
            }
            radius = max(radius / Double(count), 1e-9)
            let capTop = UVFrame(normal: axis), capBottom = UVFrame(normal: -axis)
            var reach = (low: Double.infinity, high: -Double.infinity)
            for f in chosen {
                let n = D3(faceNormal(f))
                if mode == "cylinder" && abs((n * axis).sum()) > 0.7071 { continue }
                let c = D3(faceCenter(f)) - center
                let middle = atan2((c * right).sum(), (c * front).sum())
                for h in face(f) {
                    let p = d3(corners[h]) - center
                    let x = (p * right).sum(), z = (p * front).sum(), ring = (x * x + z * z).squareRoot()
                    var turn = ring > 1e-9 * radius ? atan2(x, z) : middle
                    turn = middle + remainder(turn - middle, 2 * .pi)
                    let height = mode == "sphere" ? asin(max(-1, min(1, (p * axis).sum() / max((p * p).sum().squareRoot(), 1e-30))))
                        : (p * axis).sum() / radius
                    flat[h] = D2(turn, height) * radius
                    reach = (min(reach.low, flat[h]!.y), max(reach.high, flat[h]!.y))
                }
            }
            // Caps below the band, the far one beside the near one.
            for f in chosen where flat[face(f).lowerBound] == nil {
                let top = (D3(faceNormal(f)) * axis).sum() > 0, frame = top ? capTop : capBottom
                let shift = D2(top ? 0 : 2.2 * radius, (reach.low.isFinite ? reach.low : 0) - 1.2 * radius)
                for h in face(f) { flat[h] = frame.flat(d3(corners[h]) - center) + shift }
            }
        default:
            let quads = chosen.filter { face($0).count == 4 }
            let start = edit.point.map { p in quads.min { length(faceCenter($0) - p) < length(faceCenter($1) - p) } ?? chosen[0] } ?? chosen[0]
            for (h, value) in try quadGrid(faces, start: start).enumerated() where value != nil { flat[h] = value }
        }
        var out = uvs
        if edit.uv.fit == false {
            for h in flat.indices { if let p = flat[h] { out[h] = V2(Float(p.x), Float(-p.y)) } }
        } else {
            var a = D2(repeating: .infinity), b = -a
            for p in flat { if let p { a = pointwiseMin(a, D2(p.x, -p.y)); b = pointwiseMax(b, D2(p.x, -p.y)) } }
            let size = max(b.x - a.x, b.y - a.y)
            guard size > 0 else { throw ModelingError("uvProject: the faces project to a single point") }
            for h in flat.indices {
                if let p = flat[h] { out[h] = V2(Float((p.x - a.x) / size), Float((-p.y - a.y) / size)) }
            }
        }
        return try withUVs(out)
    }

    /// Lay chosen quads on a grid from `start`, crossing quad to quad through opposite
    /// sides, never across a seam or a sharp edge, so a tube's walk stays off its caps. Columns take the mean length of their faces' sides
    /// along them and rows likewise, so a pipe or strip unrolls at its true size. Pieces
    /// the walk cannot reach start grids of their own, set side by side. Coordinates are
    /// in meters with y up; corners of faces left out, and of chosen faces that are not
    /// quads, stay nil. `start` falls back to the first chosen quad when it is not one.
    func quadGrid(_ chosen: [Bool], start: Int) throws -> [D2?] {
        let faces = chosen.indices.map { chosen[$0] && face($0).count == 4 }
        guard let first = faces.firstIndex(of: true) else {
            throw ModelingError("Laying out quads needs four-sided faces, and none of the chosen faces has four corners")
        }
        let start = faces[start] ? start : first
        struct Cell: Hashable { let i, j: Int }
        func advance(_ h: Int, _ steps: Int) -> Int { (0..<steps).reduce(h) { h, _ in next(h) } }
        let steps = [(0, -1), (1, 0), (0, 1), (-1, 0)]
        var bottom = [Int](repeating: -1, count: faceCount), cell = [Cell](repeating: Cell(i: 0, j: 0), count: faceCount)
        var result = [D2?](repeating: nil, count: cornerCount), shift = 0.0
        let seeds = [start] + (0..<faceCount).filter { faces[$0] && $0 != start }
        for seed in seeds where bottom[seed] < 0 {
            var taken: [Cell: Int] = [:], queue = [seed], members: [Int] = []
            bottom[seed] = face(seed).lowerBound
            taken[Cell(i: 0, j: 0)] = seed
            var head = 0
            while head < queue.count {
                let f = queue[head]
                head += 1
                members.append(f)
                for k in 0..<4 {
                    let h = advance(bottom[f], k), t = twins[h]
                    guard t >= 0, !seams[edges[h]], !sharp[edges[h]] else { continue }
                    let g = cornerFaces[t], place = Cell(i: cell[f].i + steps[k].0, j: cell[f].j + steps[k].1)
                    guard faces[g], bottom[g] < 0, taken[place] == nil else { continue }
                    bottom[g] = advance(t, (4 - (k + 2) % 4) % 4)
                    cell[g] = place
                    taken[place] = g
                    queue.append(g)
                }
            }
            // Mean side lengths per column and per row.
            let lowI = members.map { cell[$0].i }.min()!, lowJ = members.map { cell[$0].j }.min()!
            let columns = members.map { cell[$0].i }.max()! - lowI + 1, rows = members.map { cell[$0].j }.max()! - lowJ + 1
            var width = [Double](repeating: 0, count: columns), widthCount = [Int](repeating: 0, count: columns)
            var height = [Double](repeating: 0, count: rows), heightCount = [Int](repeating: 0, count: rows)
            for f in members {
                let b = bottom[f], i = cell[f].i - lowI, j = cell[f].j - lowJ
                width[i] += Double(edgeLength(edges[b]) + edgeLength(edges[advance(b, 2)]))
                widthCount[i] += 2
                height[j] += Double(edgeLength(edges[advance(b, 1)]) + edgeLength(edges[advance(b, 3)]))
                heightCount[j] += 2
            }
            var x = [shift], y = [0.0]
            for i in 0..<columns { x.append(x[i] + width[i] / Double(widthCount[i])) }
            for j in 0..<rows { y.append(y[j] + height[j] / Double(heightCount[j])) }
            for f in members {
                let b = bottom[f], i = cell[f].i - lowI, j = cell[f].j - lowJ
                result[b] = D2(x[i], y[j])
                result[advance(b, 1)] = D2(x[i + 1], y[j])
                result[advance(b, 2)] = D2(x[i + 1], y[j + 1])
                result[advance(b, 3)] = D2(x[i], y[j + 1])
            }
            shift = x[columns] + 0.05 * max(x[columns] - shift, y[rows])
        }
        return result
    }

    /// Straighten: chosen quads become a rectangle grid in place, at their texel density
    /// and turned to sit closest to where they were; chosen edges in each island become a
    /// straight line between the chain's ends, spaced by the true edge lengths.
    func straighteningUV(_ picked: PolySelection, within: [Bool]?) throws -> PolyMesh {
        var out = uvs
        struct Key: Hashable { let vertex: Int; let u, v: UInt32 }
        func key(_ h: Int) -> Key { Key(vertex: corners[h], u: (uvs[h].x + 0).bitPattern, v: (uvs[h].y + 0).bitPattern) }
        if picked.element == .face {
            let chosen = picked.mask.enumerated().map { $1 && within?[$0] != false }
            guard let start = chosen.firstIndex(of: true) else { throw ModelingError("uvStraighten selects no faces") }
            let grid = try quadGrid(chosen, start: start)
            // Faces that are not quads keep their coordinates.
            let faces = chosen.indices.map { chosen[$0] && face($0).count == 4 }
            var old: [D2] = [], fresh: [D2] = [], area = 0.0, surface = 0.0, sign = 0.0, gridSign = 0.0
            for f in 0..<faceCount where faces[f] {
                area += abs(uvArea(f))
                sign += uvArea(f)
                surface += Double(faceArea(f))
                var g = 0.0
                for h in face(f) {
                    old.append(D2(Double(uvs[h].x), Double(uvs[h].y)))
                    let p = grid[h]!, q = grid[next(h)]!
                    fresh.append(D2(p.x, -p.y))
                    g += p.x * -q.y - q.x * -p.y
                }
                gridSign += g
            }
            let density = area > 0 && surface > 0 ? (area / surface).squareRoot() : 1
            if (sign < 0) != (gridSign < 0) && sign != 0 { fresh = fresh.map { D2($0.x, -$0.y) } }
            let n = Double(old.count), a = old.reduce(D2.zero, +) / n, b = fresh.reduce(D2.zero, +) / n
            var best = (error: Double.infinity, turn: 0)
            for turn in 0..<4 {
                var error = 0.0
                for (p, q) in zip(fresh, old) {
                    let d = Self.quarter(p - b, turn) * density + a - q
                    error += (d * d).sum()
                }
                if error < best.error * (1 - 1e-12) { best = (error, turn) }
            }
            var moved: [Key: V2] = [:], k = 0
            for f in 0..<faceCount where faces[f] {
                for h in face(f) {
                    let q = Self.quarter(fresh[k] - b, best.turn) * density + a, value = V2(Float(q.x), Float(q.y))
                    if moved[key(h)] == nil { moved[key(h)] = value }
                    out[h] = value
                    k += 1
                }
            }
            for h in corners.indices where !faces[cornerFaces[h]] && within?[cornerFaces[h]] != false {
                if let value = moved[key(h)] { out[h] = value }
            }
            return try withUVs(out)
        }
        let chosen = converting(picked, to: .edge).mask
        let (island, _) = uvIslands()
        var segments: [Int: [Int]] = [:], order: [Int] = []
        for e in 0..<edgeCount where chosen[e] {
            let h = edgeCorners[e]
            for side in [h, twins[h]] where side >= 0 && within?[cornerFaces[side]] != false {
                let i = island[cornerFaces[side]]
                if segments[i] == nil { order.append(i) }
                segments[i, default: []].append(side)
            }
        }
        var straightened = 0
        for i in order {
            // The chain through this island's copies of the chosen edges.
            var links: [Int: [Int]] = [:], place: [Int: V2] = [:]
            for side in segments[i]! {
                let a = corners[side], b = corners[next(side)]
                if !(links[a] ?? []).contains(b) {
                    links[a, default: []].append(b)
                    links[b, default: []].append(a)
                }
                if place[a] == nil { place[a] = uvs[side] }
                if place[b] == nil { place[b] = uvs[next(side)] }
            }
            let vertices = links.keys.sorted()
            guard vertices.allSatisfy({ links[$0]!.count <= 2 }) else {
                throw ModelingError("uvStraighten: the chosen edges branch in island \(i); choose one open chain")
            }
            guard let first = vertices.first(where: { links[$0]!.count == 1 }) else {
                throw ModelingError("uvStraighten: the chosen edges close a loop in island \(i); choose an open chain")
            }
            var path = [first], previous = -1
            while let step = links[path.last!]!.first(where: { $0 != previous }) {
                previous = path.last!
                path.append(step)
                if links[step]!.count == 1 { break }
            }
            guard path.count == vertices.count else {
                throw ModelingError("uvStraighten: the chosen edges in island \(i) are not one chain")
            }
            var along = [0.0]
            for k in 1..<path.count { along.append(along[k - 1] + Double(length(positions[path[k]] - positions[path[k - 1]]))) }
            let from = place[path[0]]!, to = place[path.last!]!, total = max(along.last!, 1e-30)
            var moved: [Key: V2] = [:]
            for (k, v) in path.enumerated() {
                let value = from + (to - from) * Float(along[k] / total)
                let old = place[v]!
                moved[Key(vertex: v, u: (old.x + 0).bitPattern, v: (old.y + 0).bitPattern)] = value
            }
            for h in corners.indices where island[cornerFaces[h]] == i && within?[cornerFaces[h]] != false {
                if let value = moved[key(h)] { out[h] = value }
            }
            straightened += 1
        }
        guard straightened > 0 else { throw ModelingError("uvStraighten selects no edges") }
        return try withUVs(out)
    }

    /// A point turned by `turn` quarter turns.
    static func quarter(_ p: D2, _ turn: Int) -> D2 {
        switch turn {
        case 1: D2(-p.y, p.x)
        case 2: -p
        case 3: D2(p.y, -p.x)
        default: p
        }
    }
}
