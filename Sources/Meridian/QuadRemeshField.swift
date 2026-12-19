import Foundation

/// Local geometry of a triangle surface: edge directions in each triangle's
/// own plane, areas, and how directions carry over from triangle to triangle.
struct QuadFrames {
    /// Unit normal and in-plane axes; `axis` runs along the first edge.
    let normal, axis, side: [D3]
    let area: [Double]
    /// Angle of each half-edge in its triangle's plane.
    let angle: [Double]

    init(_ mesh: QuadSurface) {
        let tCount = mesh.triangleCount
        var normal: [D3] = [], axis: [D3] = [], side: [D3] = [], area: [Double] = []
        normal.reserveCapacity(tCount)
        axis.reserveCapacity(tCount)
        side.reserveCapacity(tCount)
        area.reserveCapacity(tCount)
        var angle = [Double](repeating: 0, count: mesh.corner.count)
        for t in 0..<tCount {
            let doubled = mesh.doubledNormal(t), n = QuadMath.unit(doubled)
            let p0 = mesh.position[Int(mesh.corner[3 * t])]
            let p1 = mesh.position[Int(mesh.corner[3 * t + 1])]
            let p2 = mesh.position[Int(mesh.corner[3 * t + 2])]
            let x = QuadMath.unit(p1 - p0), y = QuadMath.cross(n, x)
            normal.append(n)
            axis.append(x)
            side.append(y)
            area.append(QuadMath.length(doubled) / 2)
            angle[3 * t] = 0
            let e1 = p2 - p1
            angle[3 * t + 1] = atan2(QuadMath.dot(e1, y), QuadMath.dot(e1, x))
            let e2 = p0 - p2
            angle[3 * t + 2] = atan2(QuadMath.dot(e2, y), QuadMath.dot(e2, x))
        }
        (self.normal, self.axis, self.side, self.area, self.angle) = (normal, axis, side, area, angle)
    }

    func direction(_ t: Int, _ angle: Double) -> D3 { axis[t] * cos(angle) + side[t] * sin(angle) }
    func angle(_ t: Int, of d: D3) -> Double { atan2(QuadMath.dot(d, side[t]), QuadMath.dot(d, axis[t])) }

    /// Length of an edge over the distance between the centers it parts.
    func weight(_ mesh: QuadSurface, _ h: Int) -> Double {
        let e = mesh.position[mesh.target(h)] - mesh.position[Int(mesh.corner[h])]
        return 1.5 * QuadMath.dot(e, e) / max(area[h / 3] + area[Int(mesh.twin[h]) / 3], 1e-300)
    }

    /// What to add to an angle in triangle `h / 3` to express it across edge `h`.
    func carry(_ mesh: QuadSurface, _ h: Int) -> Double { angle[Int(mesh.twin[h])] - angle[h] + .pi }
}

/// A direction the field should take in one triangle, as the fourth power of
/// a unit complex number, so a quarter turn changes nothing.
struct QuadPull {
    var direction = D2.zero
    var weight = 0.0
}

/// A cross in every triangle: four directions a quarter turn apart that quad
/// edges will follow, smooth from triangle to triangle except around a few
/// singular vertices.
struct QuadField {
    /// Angle of one arm of the cross in each triangle's plane.
    var angle: [Double]
    /// Quarter turns from the cross of triangle `h / 3` to that across edge `h`.
    var turn: [Int8]
    /// Quads missing around each vertex, compared to four on the inside and the flat count on a line:
    /// 1 where three meet, -1 where five meet.
    var index: [Int8]
    /// Per feature half-edge, the angle in its triangle of the line's direction averaged over about a quad;
    /// the edge's own angle elsewhere. The chart reads which coordinate stays constant from it.
    var lineAngle: [Double]

    /// Directions and strengths of surface bending, smoothed over about a quad.
    static func bending(_ mesh: QuadSurface, _ frames: QuadFrames, rounds: Int) -> [QuadPull] {
        let count = mesh.triangleCount
        var own = [D2](repeating: .zero, count: count)
        for h in mesh.corner.indices where mesh.twin[h] >= 0 && !mesh.feature[h] {
            let t = h / 3, g = Int(mesh.twin[h]) / 3
            let e = mesh.position[mesh.target(h)] - mesh.position[Int(mesh.corner[h])], size = QuadMath.length(e)
            guard size > 0 else { continue }
            let bend = atan2(QuadMath.dot(QuadMath.cross(frames.normal[t], frames.normal[g]), e) / size, QuadMath.dot(frames.normal[t], frames.normal[g]))
            own[t] += D2(cos(2 * frames.angle[h]), sin(2 * frames.angle[h])) * (0.5 * bend * size)
        }
        var sum = own, area = frames.area
        for _ in 0..<rounds {
            var nextSum = sum, nextArea = area
            for h in mesh.corner.indices where mesh.twin[h] >= 0 && !mesh.feature[h] {
                let g = Int(mesh.twin[h]) / 3, carry = 2 * frames.carry(mesh, h), c = cos(carry), s = sin(carry), x = sum[h / 3]
                nextSum[g] += D2(c * x.x - s * x.y, s * x.x + c * x.y)
                nextArea[g] += area[h / 3]
            }
            sum = nextSum.map { $0 * 0.25 }
            area = nextArea.map { $0 * 0.25 }
        }
        return (0..<count).map { t in
            let x = sum[t], size = (x * x).sum().squareRoot()
            guard size > 0, area[t] > 0 else { return QuadPull() }
            return QuadPull(direction: D2(x.x * x.x - x.y * x.y, 2 * x.x * x.y) / (size * size), weight: size / area[t])
        }
    }

    /// A faint preference for the model's own axes. It only decides where
    /// nothing else does: on spheres, flats and other shapes without a direction.
    static func axes(_ frames: QuadFrames) -> [D2] {
        frames.normal.indices.map { t in
            var sum = D2.zero
            for i in 0..<3 {
                let x = frames.axis[t][i], y = frames.side[t][i]
                let a = x * x - y * y, b = 2 * x * y
                sum += D2(a * a - b * b, 2 * a * b)
            }
            return sum
        }
    }

    /// Directions of the feature edges averaged symmetrically along their line over up to a quarter of a wanted quad
    /// size either way, so that a line jagged finer than the quads (a boolean seam, a crease through noise) does not
    /// set the cross turning, while a smooth curve or a line meeting a corner stays unskewed. Both sides stop at
    /// vertices where lines meet or corners sharper than 60 degrees, and are clamped to the shorter of the two walks.
    static func lineDirections(_ mesh: QuadSurface) -> [D3] {
        var edges: [Int] = [], first = [Int32](repeating: -1, count: mesh.vertexCount)
        var second = first, degree = [Int](repeating: 0, count: mesh.vertexCount)
        for h in mesh.corner.indices where mesh.feature[h] && (mesh.twin[h] < 0 || Int(mesh.twin[h]) > h) {
            for v in [Int(mesh.corner[h]), mesh.target(h)] {
                if degree[v] == 0 { first[v] = Int32(edges.count) } else if degree[v] == 1 { second[v] = Int32(edges.count) }
                degree[v] += 1
            }
            edges.append(h)
        }
        func ends(_ e: Int) -> (Int, Int) { (Int(mesh.corner[edges[e]]), mesh.target(edges[e])) }
        func vector(_ e: Int) -> D3 { mesh.position[ends(e).1] - mesh.position[ends(e).0] }
        var result = [D3](repeating: .zero, count: mesh.corner.count)
        for e in edges.indices {
            let own = vector(e), ownLen = QuadMath.length(own), (a, b) = ends(e)
            let reach = (mesh.size[a] + mesh.size[b]) / 4
            var sides: [[(D3, Double)]] = [[], []], reached = [reach, reach]
            for (si, start) in [a, b].enumerated() {
                var v = start, at = e, walked = ownLen / 2
                while degree[v] == 2 && walked < reach {
                    let next = Int(first[v]) == at ? Int(second[v]) : Int(first[v])
                    guard next != e else { break }
                    let (c, d) = ends(next), (g, k) = ends(at)
                    let far = c == v ? d : c, back = g == v ? k : g
                    let away = QuadMath.unit(mesh.position[far] - mesh.position[v]), behind = QuadMath.unit(mesh.position[back] - mesh.position[v])
                    guard QuadMath.dot(away, behind) < -0.5 else { break }
                    let step = vector(next), span = QuadMath.length(step)
                    let aligned = QuadMath.dot(step, own) < 0 ? -step : step
                    sides[si].append((aligned, span))
                    walked += span
                    (v, at) = (far, next)
                }
                reached[si] = min(reach, walked)
            }
            let limit = min(reached[0], reached[1])
            var sum = own
            for si in 0..<2 {
                var walked = ownLen / 2
                for (step, span) in sides[si] where walked < limit {
                    let weight = span > 0 ? min(1, (limit - walked) / span) : 0
                    sum += step * weight
                    walked += span
                }
            }
            let h = edges[e]
            result[h] = sum
            if mesh.twin[h] >= 0 { result[Int(mesh.twin[h])] = sum }
        }
        return result
    }

    /// Find the smoothest field that follows the feature lines exactly and
    /// the pulls as far as they are strong.
    init(_ mesh: QuadSurface, _ frames: QuadFrames, pulls: [QuadPull], threads: Int) {
        let count = mesh.triangleCount
        // Triangles on a feature line take its direction.
        var fixed = [D2?](repeating: nil, count: count), along = [Double](repeating: 0, count: count)
        let lines = Self.lineDirections(mesh)
        lineAngle = frames.angle
        for h in mesh.corner.indices where mesh.feature[h] && lines[h] != .zero {
            lineAngle[h] = frames.angle(h / 3, of: lines[h])
        }
        for h in mesh.corner.indices where mesh.feature[h] && fixed[h / 3] == nil {
            fixed[h / 3] = D2(cos(4 * lineAngle[h]), sin(4 * lineAngle[h]))
            along[h / 3] = lineAngle[h]
        }
        var size = [Double](repeating: 0, count: count), total = 0.0
        for t in 0..<count {
            size[t] = (0..<3).reduce(0) { $0 + mesh.size[Int(mesh.corner[3 * t + $1])] } / 3
            total += frames.area[t]
        }
        // Crossing an edge along which the wanted size changes turns the cross a little; this is
        // what lets squares grow or shrink without shearing.
        var carry = [Double](repeating: 0, count: mesh.corner.count)
        for h in mesh.corner.indices where mesh.twin[h] >= 0 {
            let a = Int(mesh.corner[h]), b = mesh.target(h)
            carry[h] = frames.carry(mesh, h) + log(mesh.size[a] / mesh.size[b]) / frames.weight(mesh, h)
        }
        // Dual graph of the free triangles.
        var start = [Int32](repeating: 0, count: count + 1), column: [Int32] = [], centers: [D3] = []
        column.reserveCapacity(count * 3)
        centers.reserveCapacity(count)
        for t in 0..<count {
            for h in 3 * t..<3 * t + 3 where mesh.twin[h] >= 0 { column.append(mesh.twin[h] / 3) }
            start[t + 1] = Int32(column.count)
            let c0 = mesh.position[Int(mesh.corner[3 * t])]
            let c1 = mesh.position[Int(mesh.corner[3 * t + 1])]
            let c2 = mesh.position[Int(mesh.corner[3 * t + 2])]
            centers.append((c0 + c1 + c2) / 3)
        }
        var place = [Int32](repeating: -1, count: count), owner: [Int32] = [], active: [Int32] = []
        for t in 0..<count where fixed[t] == nil {
            place[t] = Int32(owner.count)
            active.append(Int32(t))
            owner.append(Int32(t))
            owner.append(Int32(t))
        }
        let ordering = QuadFactor.Ordering(active: active, points: centers, neighbors: (start, column), threads: threads)
        var symbolic2: QuadFactor.Symbolic?
        var baseEntries: QuadEntries?, baseConstant: [Double] = [], diagIndex: [Int32] = [], diagMass: [Double] = []
        let bias = Self.axes(frames)
        // On a flat patch bounded by nearly 4-fold-isotropic feature loops (such as a circular annulus or disk),
        // the 4-RoSy field decays rapidly away from the rim and the world-axis tie-breaker would cancel it into
        // spurious singularity pairs. Suppress the bias pull on those patches while keeping the diagonal damping.
        var dropBias = [Bool](repeating: false, count: count)
        var flatComp = [Int](repeating: -1, count: count)
        var flatQueue: [Int] = []
        for seed in 0..<count where place[seed] >= 0 && pulls[seed].weight < 1e-4 && flatComp[seed] < 0 {
            flatComp[seed] = seed
            flatQueue.removeAll(keepingCapacity: true)
            flatQueue.append(seed)
            let refN = frames.normal[seed], refA = frames.axis[seed], refS = frames.side[seed]
            var qi = 0, seenFixed = Set<Int>(), sumC = 0.0, sumS = 0.0, sumW = 0.0
            while qi < flatQueue.count {
                let t = flatQueue[qi]; qi += 1
                for h in 3 * t..<3 * t + 3 where !mesh.feature[h] && mesh.twin[h] >= 0 {
                    let g = Int(mesh.twin[h]) / 3
                    if place[g] >= 0 && pulls[g].weight < 1e-4 && flatComp[g] < 0 {
                        flatComp[g] = seed
                        flatQueue.append(g)
                    } else if let fv = fixed[g], !seenFixed.contains(g), QuadMath.dot(frames.normal[g], refN) > 0.999 {
                        seenFixed.insert(g)
                        let cb = QuadMath.dot(frames.axis[g], refA), sb = QuadMath.dot(frames.axis[g], refS)
                        let c2 = cb * cb - sb * sb, s2 = 2 * cb * sb
                        let c4 = c2 * c2 - s2 * s2, s4 = 2 * c2 * s2
                        let w = frames.area[g]
                        sumC += w * (fv.x * c4 - fv.y * s4)
                        sumS += w * (fv.x * s4 + fv.y * c4)
                        sumW += w
                    }
                }
            }
            if flatQueue.count >= 8 && sumW > 0 && (sumC * sumC + sumS * sumS).squareRoot() < 0.05 * sumW {
                for t in flatQueue { dropBias[t] = true }
            }
        }
        var field = (0..<count).map { fixed[$0] ?? pulls[$0].direction * min(1, pulls[$0].weight) + bias[$0] * 0.1 }
        func solver(_ reach: Double) -> (QuadFactor, [Double]) {
            let invReach2 = 1.0 / (reach * reach)
            if let cached = baseEntries {
                var vals = cached.value
                for k in diagIndex.indices {
                    let p = Int(diagIndex[k]), m = diagMass[k] * invReach2
                    vals[p] += m
                    vals[p + 1] += m
                }
                return (QuadFactor(symbolic: symbolic2!, values: vals, threads: threads), baseConstant)
            }
            var entries = QuadEntries(), constant = [Double](repeating: 0, count: owner.count)
            entries.row.reserveCapacity(owner.count * 4)
            entries.column.reserveCapacity(owner.count * 4)
            entries.value.reserveCapacity(owner.count * 4)
            diagIndex.reserveCapacity(owner.count / 2)
            diagMass.reserveCapacity(owner.count / 2)
            for t in 0..<count where place[t] >= 0 {
                let i = Int(place[t]), unit = frames.area[t] / (size[t] * size[t])
                let faint = 0.02 * unit
                var diagonal = unit * pulls[t].weight + faint
                let pull = pulls[t].direction * (unit * pulls[t].weight) + (dropBias[t] ? D2.zero : bias[t] * faint)
                constant[i] += pull.x
                constant[i + 1] += pull.y
                for h in 3 * t..<3 * t + 3 where mesh.twin[h] >= 0 {
                    let g = Int(mesh.twin[h]) / 3, w = frames.weight(mesh, h), c = cos(4 * carry[h]), s = sin(4 * carry[h])
                    diagonal += w
                    if let known = fixed[g] {
                        constant[i] += w * (c * known.x + s * known.y)
                        constant[i + 1] += w * (c * known.y - s * known.x)
                    } else if t < g {
                        // z[g] should be z[t] turned by the carry.
                        let j = Int(place[g])
                        entries.add(j, i, -w * c)
                        entries.add(j, i + 1, w * s)
                        entries.add(j + 1, i, -w * s)
                        entries.add(j + 1, i + 1, -w * c)
                    }
                }
                diagIndex.append(Int32(entries.value.count))
                diagMass.append(frames.area[t])
                entries.add(i, i, diagonal)
                entries.add(i + 1, i + 1, diagonal)
            }
            symbolic2 = QuadFactor.Symbolic(owner: owner, ordering: ordering, entries: entries, threads: threads)
            baseEntries = entries
            baseConstant = constant
            var vals = entries.value
            for k in diagIndex.indices {
                let p = Int(diagIndex[k]), m = diagMass[k] * invReach2
                vals[p] += m
                vals[p + 1] += m
            }
            return (QuadFactor(symbolic: symbolic2!, values: vals, threads: threads), constant)
        }
        var solveRight = [Double](repeating: 0, count: owner.count)
        var solveOut = [Double](repeating: 0, count: owner.count)
        var workspace = QuadFactor.SolveWorkspace()
        func round(_ system: (QuadFactor, [Double]), reach: Double, keepLength: Bool) {
            let base = system.1
            let reach2 = reach * reach
            for k in 0..<solveRight.count { solveRight[k] = base[k] }
            for t in 0..<count where place[t] >= 0 {
                let i = Int(place[t]), mass = frames.area[t] / reach2
                solveRight[i] += mass * field[t].x
                solveRight[i + 1] += mass * field[t].y
            }
            system.0.solve(solveRight, into: &solveOut, workspace: &workspace)
            var largest = 1e-300
            for t in 0..<count where place[t] >= 0 {
                field[t] = D2(solveOut[Int(place[t])], solveOut[Int(place[t]) + 1])
                largest = max(largest, (field[t] * field[t]).sum())
            }
            let shared = keepLength ? 1 / largest.squareRoot() : 0
            let minOwn = 1e-12 * max(largest.squareRoot(), 1e-12)
            for t in 0..<count where place[t] >= 0 {
                let own = (field[t] * field[t]).sum().squareRoot()
                field[t] = keepLength ? field[t] * min(1 / max(own, 1e-300), shared * 4) : own > minOwn ? field[t] / own : field[t]
            }
        }
        if !owner.isEmpty {
            let far = total.squareRoot() * 0.7
            let first = solver(far)
            for _ in 0..<6 { round(first, reach: far, keepLength: true) }
            // Short heat flow between unit crosses moves singular points apart and cancels pairs.
            let typical = (total / Double(count) * 2.3).squareRoot() * 2
            let near = min(far, typical * 4)
            let second = solver(near)
            for _ in 0..<12 { round(second, reach: near, keepLength: false) }
        }
        angle = (0..<count).map { fixed[$0] == nil ? atan2(field[$0].y, field[$0].x) / 4 : along[$0] }
        turn = [Int8](repeating: 0, count: mesh.corner.count)
        index = []
        for h in mesh.corner.indices where Int(mesh.twin[h]) > h {
            let gap = angle[h / 3] + carry[h] - angle[Int(mesh.twin[h]) / 3]
            let quarters = Int((gap / (.pi / 2)).rounded())
            turn[h] = Int8(((quarters % 4) + 4) % 4)
            turn[Int(mesh.twin[h])] = Int8((4 - turn[h]) % 4)
        }
        index = Self.indices(mesh, frames, angle: angle, turn: turn)
        guard !owner.isEmpty else { return }
        // With the turns settled the angles obey a linear law. Solving it once more spreads each
        // singular vertex's turning evenly around that vertex, where the flow above leaves the
        // center of the turning anywhere within a triangle of it.
        var entries = QuadEntries(), right = [Double](repeating: 0, count: owner.count / 2), single: [Int32] = []
        for t in 0..<count where place[t] >= 0 {
            let i = Int(place[t]) / 2, unit = frames.area[t] / (size[t] * size[t])
            single.append(Int32(t))
            var diagonal = unit * (pulls[t].weight + 0.02)
            if pulls[t].weight > 0 {
                let wanted = atan2(pulls[t].direction.y, pulls[t].direction.x)
                right[i] -= unit * pulls[t].weight * remainder(4 * angle[t] - wanted, 2 * .pi) / 4
            }
            for h in 3 * t..<3 * t + 3 where mesh.twin[h] >= 0 {
                let g = Int(mesh.twin[h]) / 3, w = frames.weight(mesh, h)
                diagonal += w
                right[i] -= w * remainder(angle[t] + carry[h] - angle[g] - Double(turn[h]) * .pi / 2, 2 * .pi)
                if place[g] >= 0 && t < g { entries.add(Int(place[g]) / 2, i, -w) }
            }
            entries.add(i, i, diagonal)
        }
        let symbolic1 = QuadFactor.Symbolic(owner: single, ordering: ordering, entries: entries, threads: threads)
        var change: [Double] = []
        QuadFactor(symbolic: symbolic1, values: entries.value, threads: threads).solve(right, into: &change, workspace: &workspace)
        for t in 0..<count where place[t] >= 0 { angle[t] += change[Int(place[t]) / 2] }
    }

    /// Quads missing around every vertex, from the turning of the cross across its fan.
    static func indices(_ mesh: QuadSurface, _ frames: QuadFrames, angle: [Double], turn: [Int8]) -> [Int8] {
        (0..<mesh.vertexCount).map { v in
            guard mesh.outgoing[v] >= 0, !mesh.isBorder(v) else { return 0 }
            // Walk the fan counterclockwise: from each triangle to the next across its last edge.
            var sum = 0.0
            mesh.forEachOutgoing(v) { h in
                let p = QuadSurface.prev(h), t = h / 3, g = Int(mesh.twin[p]) / 3
                let angleHere = cornerAngle(mesh, h)
                var gap = angle[t] + frames.carry(mesh, p) - angle[g] - Double(turn[p]) * .pi / 2
                gap = remainder(gap, 2 * .pi)
                sum += angleHere + gap
            }
            return Int8(max(-100, min(100, 4 - (sum / (.pi / 2)).rounded())))
        }
    }

    static func cornerAngle(_ mesh: QuadSurface, _ h: Int) -> Double {
        let p = mesh.position[Int(mesh.corner[h])]
        let a = mesh.position[mesh.target(h)] - p, b = mesh.position[Int(mesh.corner[QuadSurface.prev(h)])] - p
        return atan2(QuadMath.length(QuadMath.cross(a, b)), QuadMath.dot(a, b))
    }
}
