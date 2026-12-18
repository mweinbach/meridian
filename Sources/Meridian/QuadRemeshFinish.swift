import Foundation

/// The last steps on a quad mesh read off a grid: close the few places the
/// grid left open, even the quads out along the surface, and put every vertex
/// back on the source.
extension QuadCage {
    private struct Side: Hashable { let a, b: Int32 }

    /// Fill every opening that is not a border of the surface. Openings with
    /// an even number of sides take quads only; an odd one needs one triangle,
    /// stored as a quad whose last corner is -1. Returns the faces added.
    mutating func close() -> Int {
        // A side used twice the same way cannot stay: keep the first face.
        var used = Set<Side>(), kept: [Int] = []
        for (f, quad) in quads.enumerated() {
            let sides = (0..<4).map { Side(a: quad[$0], b: quad[($0 + 1) & 3]) }
            guard !sides.contains(where: { used.contains($0) }) else { continue }
            sides.forEach { used.insert($0) }
            kept.append(f)
        }
        if kept.count < quads.count {
            quads = kept.map { quads[$0] }
            lines = kept.map { lines[$0] }
        }
        // Sides without a partner that are not borders, turned around: what a filling face must run along.
        var onward = [[Int32]](repeating: [], count: position.count), open = 0
        for (f, quad) in quads.enumerated() {
            for k in 0..<4 where lines[f] & (16 << UInt8(k)) == 0 {
                let a = quad[k], b = quad[(k + 1) & 3]
                if !used.contains(Side(a: b, b: a)) {
                    onward[Int(b)].append(a)
                    open += 1
                }
            }
        }
        guard open > 0 else { return 0 }
        var added = 0
        func length(_ a: Int32, _ b: Int32) -> Double { QuadMath.length(position[Int(a)] - position[Int(b)]) }
        func fill(_ loop: [Int32]) {
            var loop = loop
            while loop.count > 4 {
                // Cut off the four corners whose new side is shortest and not in use yet.
                var best = -1, cost = Double.infinity
                for i in loop.indices {
                    let a = loop[i], d = loop[(i + 3) % loop.count]
                    guard !used.contains(Side(a: a, b: d)), !used.contains(Side(a: d, b: a)) else { continue }
                    let size = length(a, d)
                    if size < cost { (best, cost) = (i, size) }
                }
                guard best >= 0 else { return }
                let n = loop.count, a = loop[best], b = loop[(best + 1) % n], c = loop[(best + 2) % n], d = loop[(best + 3) % n]
                quads.append(SIMD4(a, b, c, d))
                lines.append(0)
                used.insert(Side(a: d, b: a))
                added += 1
                loop = loop.indices.filter { $0 != (best + 1) % n && $0 != (best + 2) % n }.map { loop[$0] }
            }
            guard loop.count >= 3, Set(loop).count == loop.count else { return }
            quads.append(SIMD4(loop[0], loop[1], loop[2], loop.count == 4 ? loop[3] : -1))
            lines.append(0)
            added += 1
        }
        for start in 0..<position.count {
            while let first = onward[start].popLast() {
                var path = [Int32(start), first], place = [Int32(start): 0, first: 1]
                while true {
                    let at = Int(path[path.count - 1])
                    guard let next = onward[at].popLast() else { break }
                    if let seen = place[next] {
                        // A circle closed: fill it and go on with what is left of the path.
                        fill(Array(path[seen...]))
                        for v in path[(seen + 1)...] { place[v] = nil }
                        path.removeSubrange((seen + 1)...)
                        if seen == 0 { break }
                    } else {
                        place[next] = path.count
                        path.append(next)
                    }
                }
            }
        }
        return added
    }

    /// On a symmetry half-mesh whose source has no open borders off the mirror plane,
    /// clear any spurious border flag that partial grid-edge overlap placed on an unpaired
    /// side reaching off the plane, mark every unpaired on-plane side as a symmetry-plane
    /// border, and lock its endpoints on the plane so cleanup, settling and unfolding keep
    /// them welded when mirrored. Paired interior sides are left untouched.
    mutating func normalizeSymmetryBorders(axis: Int, planeOnly: Bool) {
        guard planeOnly else { return }
        func onPlane(_ v: Int32) -> Bool { abs(position[Int(v)][axis]) < 1e-6 }
        var used = Set<Side>()
        for quad in quads {
            let n = quad.w < 0 ? 3 : 4
            for k in 0..<n { used.insert(Side(a: quad[k], b: quad[(k + 1) % n])) }
        }
        for (f, quad) in quads.enumerated() {
            let n = quad.w < 0 ? 3 : 4
            for k in 0..<n {
                let a = quad[k], b = quad[(k + 1) % n]
                guard !used.contains(Side(a: b, b: a)) else { continue }
                let bothOnPlane = onPlane(a) && onPlane(b)
                let bit = UInt8(16 << k)
                if !bothOnPlane {
                    if lines[f] & bit != 0 { lines[f] &= ~UInt8(17 << k) }
                } else {
                    lines[f] |= UInt8(17 << k)
                    for v in [Int(a), Int(b)] {
                        position[v][axis] = 0
                        if hold[v] == .free { hold[v] = .line }
                    }
                }
            }
        }
    }

    /// Lock every on-plane vertex of a border or unpaired side onto the mirror plane so
    /// later cleanup, settling and unfolding cannot pull a seam vertex off `0`.
    mutating func lockSymmetryBorders(axis: Int) {
        func onPlane(_ v: Int32) -> Bool { abs(position[Int(v)][axis]) < 1e-6 }
        var used = Set<Side>()
        for quad in quads {
            let n = quad.w < 0 ? 3 : 4
            for k in 0..<n { used.insert(Side(a: quad[k], b: quad[(k + 1) % n])) }
        }
        for (f, quad) in quads.enumerated() {
            let n = quad.w < 0 ? 3 : 4
            for k in 0..<n {
                let a = quad[k], b = quad[(k + 1) % n]
                let isBorder = lines[f] & UInt8(16 << k) != 0
                let isUnpaired = !used.contains(Side(a: b, b: a))
                guard isBorder || isUnpaired else { continue }
                for v in [a, b] where onPlane(v) {
                    let i = Int(v)
                    position[i][axis] = 0
                    if hold[i] == .free { hold[i] = .line }
                }
            }
        }
    }

    /// Close non-border open chains whose endpoints lie on the symmetry plane
    /// (for example where a broken grid cell dropped out against the mirror seam).
    /// Returns the number of faces appended.
    mutating func closeSymmetryNotches(axis: Int, project: (D3) -> D3) -> Int {
        var used = Set<Side>()
        for quad in quads {
            let n = quad.w < 0 ? 3 : 4
            for k in 0..<n { used.insert(Side(a: quad[k], b: quad[(k + 1) % n])) }
        }
        var onward = [[Int32]](repeating: [], count: position.count)
        var sideOwner: [Side: (face: Int, side: Int)] = [:]
        var openCount = 0
        for (f, quad) in quads.enumerated() {
            let n = quad.w < 0 ? 3 : 4
            for k in 0..<n where lines[f] & (16 << UInt8(k)) == 0 {
                let a = quad[k], b = quad[(k + 1) % n]
                if !used.contains(Side(a: b, b: a)) {
                    onward[Int(b)].append(a)
                    sideOwner[Side(a: b, b: a)] = (f, k)
                    openCount += 1
                }
            }
        }
        guard openCount > 0 else { return 0 }
        for v in onward.indices where onward[v].count > 1 { onward[v].sort() }

        func onPlane(_ v: Int32) -> Bool { abs(position[Int(v)][axis]) < 1e-6 }
        func edgeLength(_ a: Int32, _ b: Int32) -> Double { QuadMath.length(position[Int(a)] - position[Int(b)]) }
        func makePlaneVertex(between a: Int32, and b: Int32, t: Double = 0.5) -> Int32 {
            let pa = position[Int(a)], pb = position[Int(b)]
            let span = QuadMath.length(pb - pa)
            var raw = pa + (pb - pa) * t
            raw[axis] = 0
            let snapped = project(raw)
            let chosen: D3
            if span > 1e-12,
               QuadMath.length(snapped - pa) > 0.1 * span,
               QuadMath.length(snapped - pb) > 0.1 * span,
               QuadMath.length(snapped - raw) < span {
                chosen = snapped
            } else {
                chosen = raw
            }
            let id = Int32(position.count)
            position.append(chosen)
            hold.append(.line)
            triangle.append(triangle[Int(a)])
            return id
        }

        var added = 0
        func emit(_ face: SIMD4<Int32>, border: Set<Side>) {
            let n = face.w < 0 ? 3 : 4
            var mask: UInt8 = 0
            for k in 0..<n {
                let s = Side(a: face[k], b: face[(k + 1) % n])
                used.insert(s)
                if border.contains(s) { mask |= 17 << UInt8(k) }
            }
            quads.append(face)
            lines.append(mask)
            added += 1
        }
        func fillLoop(_ initial: [Int32], border: Set<Side>) {
            var loop = initial
            while loop.count > 4 {
                var best = -1, cost = Double.infinity
                for i in loop.indices {
                    let a = loop[i], d = loop[(i + 3) % loop.count]
                    guard a != d, !used.contains(Side(a: a, b: d)), !used.contains(Side(a: d, b: a)) else { continue }
                    let size = edgeLength(a, d)
                    if size < cost { (best, cost) = (i, size) }
                }
                guard best >= 0 else { return }
                let n = loop.count
                let a = loop[best], b = loop[(best + 1) % n], c = loop[(best + 2) % n], d = loop[(best + 3) % n]
                emit(SIMD4(a, b, c, d), border: border)
                loop = loop.indices.filter { $0 != (best + 1) % n && $0 != (best + 2) % n }.map { loop[$0] }
            }
            guard loop.count >= 3, Set(loop).count == loop.count else { return }
            emit(SIMD4(loop[0], loop[1], loop[2], loop.count == 4 ? loop[3] : -1), border: border)
        }

        // Start at plane vertices that have an outgoing unpaired non-border side and stop at the first
        // plane vertex reached, so consecutive or pinched notches touching on the plane are each closed.
        var cursor = [Int](repeating: 0, count: position.count)
        let originalCount = position.count
        for start in 0..<originalCount where onPlane(Int32(start)) && !onward[start].isEmpty {
            while cursor[start] < onward[start].count {
                let first = onward[start][cursor[start]]
                cursor[start] += 1
                var chain = [Int32(start), first]
                var visited = Set(chain)
                var valid = true
                while !onPlane(chain[chain.count - 1]) {
                    let at = Int(chain[chain.count - 1])
                    guard cursor[at] < onward[at].count else { valid = false; break }
                    let next = onward[at][cursor[at]]
                    cursor[at] += 1
                    guard visited.insert(next).inserted else { valid = false; break }
                    chain.append(next)
                }
                let head = chain[0], tail = chain[chain.count - 1]
                let edges = chain.count - 1
                guard valid, head != tail, onPlane(tail) else { continue }
                if edges == 1 {
                    if let owner = sideOwner[Side(a: head, b: tail)] {
                        lines[owner.face] |= 17 << UInt8(owner.side)
                    }
                    for v in [Int(head), Int(tail)] {
                        position[v][axis] = 0
                        if hold[v] == .free { hold[v] = .line }
                    }
                    continue
                }
                if edges == 2 {
                    // Place corner 0 at the interior vertex so triangle fanning stays non-degenerate
                    // even when head, mid and tail are nearly collinear on the symmetry plane.
                    let mid = makePlaneVertex(between: tail, and: head)
                    emit(SIMD4(chain[1], tail, mid, head), border: [Side(a: tail, b: mid), Side(a: mid, b: head)])
                    continue
                }
                if edges % 2 == 1 {
                    if !used.contains(Side(a: tail, b: head)) && !used.contains(Side(a: head, b: tail)) {
                        fillLoop(chain, border: [Side(a: tail, b: head)])
                    } else {
                        let m1 = makePlaneVertex(between: tail, and: head, t: 1.0 / 3.0)
                        let m2 = makePlaneVertex(between: tail, and: head, t: 2.0 / 3.0)
                        fillLoop(chain + [m1, m2], border: [Side(a: tail, b: m1), Side(a: m1, b: m2), Side(a: m2, b: head)])
                    }
                } else {
                    let mid = makePlaneVertex(between: tail, and: head)
                    let border: Set<Side> = [Side(a: tail, b: mid), Side(a: mid, b: head)]
                    // Connect mid into the interior first so it avoids dropping to valence 2.
                    if !used.contains(Side(a: chain[2], b: mid)) && !used.contains(Side(a: mid, b: chain[2])) {
                        emit(SIMD4(chain[0], chain[1], chain[2], mid), border: border)
                        fillLoop(Array(chain[2...]) + [mid], border: border)
                    } else {
                        fillLoop(chain + [mid], border: border)
                    }
                }
            }
        }
        return added
    }

    /// Midpoints of face sides that still lack an opposite face: every non-border unpaired side,
    /// and (when a symmetry half-mesh has no borders off the mirror plane) any unpaired side that
    /// leaves the mirror plane or lacks a border flag and so will not weld when mirrored.
    func unclosedPlaces(symmetryAxis axis: Int? = nil, planeOnly: Bool = false) -> [D3] {
        var used = Set<Side>()
        for quad in quads {
            let n = quad.w < 0 ? 3 : 4
            for k in 0..<n { used.insert(Side(a: quad[k], b: quad[(k + 1) % n])) }
        }
        var places: [D3] = []
        for (f, quad) in quads.enumerated() {
            let n = quad.w < 0 ? 3 : 4
            for k in 0..<n {
                let a = quad[k], b = quad[(k + 1) % n]
                guard !used.contains(Side(a: b, b: a)) else { continue }
                let isBorder = lines[f] & (16 << UInt8(k)) != 0
                let openOnSymmetry: Bool
                if let axis, planeOnly {
                    openOnSymmetry = abs(position[Int(a)][axis]) >= 1e-6 || abs(position[Int(b)][axis]) >= 1e-6
                } else {
                    openOnSymmetry = false
                }
                if !isBorder || openOnSymmetry {
                    places.append((position[Int(a)] + position[Int(b)]) * 0.5)
                }
            }
        }
        return places
    }

    /// Give every separate fan of faces its own vertex and drop vertices no face uses.
    mutating func untangle() {
        var fans: [Side: Int] = [:]
        for (f, quad) in quads.enumerated() {
            let n = quad.w < 0 ? 3 : 4
            for k in 0..<n { fans[Side(a: quad[k], b: quad[(k + 1) % n])] = f * 4 + k }
        }
        var owner = [Int32](repeating: -1, count: quads.count * 4)
        var fresh: [D3] = [], freshHold: [Hold] = [], freshTriangle: [Int32] = []
        for (f, quad) in quads.enumerated() {
            let n = quad.w < 0 ? 3 : 4
            for k in 0..<n where owner[f * 4 + k] < 0 {
                let v = quad[k], name = Int32(fresh.count)
                fresh.append(position[Int(v)])
                freshHold.append(hold[Int(v)])
                freshTriangle.append(triangle[Int(v)])
                // Walk the fan both ways from this corner.
                var corner = f * 4 + k
                while owner[corner] < 0 {
                    owner[corner] = name
                    let face = quads[corner / 4], sides = face.w < 0 ? 3 : 4, before = face[(corner % 4 + sides - 1) % sides]
                    guard let across = fans[Side(a: v, b: before)] else { break }
                    corner = across
                }
                corner = f * 4 + k
                while true {
                    let face = quads[corner / 4], sides = face.w < 0 ? 3 : 4, after = face[(corner % 4 + 1) % sides]
                    guard let across = fans[Side(a: after, b: v)] else { break }
                    let onward = across / 4 * 4 + (across % 4 + 1) % (quads[across / 4].w < 0 ? 3 : 4)
                    guard owner[onward] < 0 else { break }
                    owner[onward] = name
                    corner = onward
                }
            }
        }
        for f in quads.indices {
            for k in 0..<4 where quads[f][k] >= 0 { quads[f][k] = owner[f * 4 + k] }
        }
        (position, hold, triangle) = (fresh, freshHold, freshTriangle)
    }

    /// Even out the free vertices along the surface and drop them back onto
    /// it. `project` returns the nearest surface point for a point and the
    /// normal it should agree with.
    mutating func settle(rounds: Int, threads: Int, onto project: ([D3], [D3]) -> [D3]) {
        var start = [Int32](repeating: 0, count: position.count + 1)
        for quad in quads { for k in 0..<4 where quad[k] >= 0 { start[Int(quad[k]) + 1] += 1 } }
        for v in 0..<position.count { start[v + 1] += start[v] }
        var fill = Array(start.dropLast()), around = [Int32](repeating: 0, count: Int(start[position.count]))
        for (f, quad) in quads.enumerated() {
            for k in 0..<4 where quad[k] >= 0 {
                around[Int(fill[Int(quad[k])])] = Int32(f * 4 + k)
                fill[Int(quad[k])] += 1
            }
        }
        let block = 1024, count = position.count
        for round in 0...rounds {
            let now = position, quads = quads, hold = hold, start = start, around = around
            let moved = formParallelMap((count + block - 1) / block, threads: threads) { job -> [(D3, D3)] in
                (job * block..<min(count, (job + 1) * block)).map { v in
                    let p = now[v]
                    var sum = D3.zero, weight = 0.0, normal = D3.zero
                    for i in Int(start[v])..<Int(start[v + 1]) {
                        let face = quads[Int(around[i]) / 4], k = Int(around[i]) % 4, n = face.w < 0 ? 3 : 4
                        let a = now[Int(face[(k + 1) % n])], b = now[Int(face[(k + n - 1) % n])]
                        normal += QuadMath.cross(a - p, b - p)
                        // Each neighbor along an edge is seen from both faces beside it.
                        sum += a + b
                        weight += 2
                    }
                    let n = QuadMath.unit(normal)
                    guard hold[v] == .free, weight > 0, n != .zero, round < rounds else { return (p, hold[v] == .free ? n : .zero) }
                    let shift = sum / weight - p
                    return (p + (shift - n * QuadMath.dot(shift, n)) * 0.6, n)
                }
            }.flatMap { $0 }
            position = project(moved.map(\.0), moved.map(\.1))
        }
    }

    /// Turn back the faces that came to face against the surface, as happens
    /// in a groove narrower than a quad: their free corners move to the middle
    /// of their neighbors and back onto the surface, until no face is turned
    /// or the rounds run out. Faces that snapping pulls right back into a narrow
    /// groove are eased halfway toward their neighbors without re-projecting.
    /// Returns the faces still turned.
    mutating func unfold(rounds: Int, nearest: ([D3]) -> [(point: D3, normal: D3)]) -> Int {
        func turned(margin: Double = 0) -> [Int] {
            let source = nearest(quads.map { quad -> D3 in
                let n = quad.w < 0 ? 3 : 4
                return (0..<n).reduce(D3.zero) { $0 + position[Int(quad[$1])] } / Double(n)
            })
            return quads.indices.filter { f in
                let quad = quads[f], a = position[Int(quad.x)], b = position[Int(quad.y)], c = position[Int(quad.z)]
                let normal = quad.w < 0 ? QuadMath.cross(b - a, c - a) : QuadMath.cross(c - a, position[Int(quad.w)] - b)
                if margin == 0 { return QuadMath.dot(normal, source[f].normal) < 0 }
                return QuadMath.dot(normal, source[f].normal) <= margin * QuadMath.length(normal)
            }
        }
        func targets(for faces: [Int], expand: Bool) -> [(Int, D3)] {
            var moving = [Bool](repeating: false, count: position.count)
            for f in faces {
                for k in 0..<4 where quads[f][k] >= 0 && hold[Int(quads[f][k])] == .free { moving[Int(quads[f][k])] = true }
            }
            if expand {
                let seed = moving
                for quad in quads {
                    let n = quad.w < 0 ? 3 : 4
                    guard (0..<n).contains(where: { seed[Int(quad[$0])] }) else { continue }
                    for k in 0..<n where hold[Int(quad[k])] == .free { moving[Int(quad[k])] = true }
                }
            }
            var sum = [D3](repeating: .zero, count: position.count), weight = [Double](repeating: 0, count: position.count)
            for quad in quads {
                let n = quad.w < 0 ? 3 : 4
                for k in 0..<n where moving[Int(quad[k])] {
                    sum[Int(quad[k])] += position[Int(quad[(k + 1) % n])] + position[Int(quad[(k + n - 1) % n])]
                    weight[Int(quad[k])] += 2
                }
            }
            return moving.indices.compactMap { moving[$0] && weight[$0] > 0 ? ($0, sum[$0] / weight[$0]) : nil }
        }
        var bad = turned()
        for _ in 0..<rounds where !bad.isEmpty {
            let list = targets(for: bad, expand: false)
            guard !list.isEmpty else { break }
            let placed = nearest(list.map(\.1))
            for (i, item) in list.enumerated() { position[item.0] = placed[i].point }
            bad = turned()
        }
        if !bad.isEmpty && rounds > 0 {
            // Re-projecting keeps pulling these corners into a groove narrower than a quad; ease them gently off it.
            let margin = 1e-3
            var stuck = turned(margin: margin), expand = false, stalled = 0, step = 0.5
            for _ in 0..<28 where !stuck.isEmpty {
                let list = targets(for: stuck, expand: expand)
                guard !list.isEmpty else { break }
                let saved = position
                for (v, goal) in list { position[v] = position[v] + (goal - position[v]) * step }
                let next = turned(margin: margin)
                if next.count <= stuck.count {
                    stalled = next.count < stuck.count ? 0 : stalled + 1
                    stuck = next
                } else {
                    position = saved
                    if step > 0.15 {
                        step *= 0.5
                    } else if !expand {
                        expand = true
                        step = 0.25
                        stalled = 0
                    } else {
                        break
                    }
                }
                if stalled >= 4 && !expand {
                    expand = true
                    step = 0.5
                    stalled = 0
                } else if stalled >= 14 { break }
            }
            bad = turned()
        }
        return bad.count
    }
}
