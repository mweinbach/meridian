import Foundation

/// Fewer irregular vertices on a finished cage, by two changes that keep every
/// face a quad: turning an edge inside the hexagon of its two quads, and
/// collapsing a quad across its diagonal. Only free vertices, off every feature
/// line and border, change valence or place.
///
/// The rule: a change is made when it lowers the sum over the vertices it
/// touches of how far each is from four neighbors, and the quads it leaves,
/// with the vertices it moved set to the middle of their neighbors, are no
/// further from square than the ones it removes, measured as the worst corner's
/// distance from a right angle. Changes are tried in index order, a vertex at
/// most once a round, so the result does not depend on anything but the cage.
extension QuadCage {
    private struct Pair: Hashable { let a, b: Int32 }

    /// Returns the number of changes made.
    @discardableResult
    mutating func cancelIrregularPairs(rounds: Int = 6) -> Int {
        var made = 0
        for _ in 0..<rounds {
            let count = cancelOnce()
            made += count
            if count == 0 { break }
        }
        if made > 0 { dropUnused() }
        return made
    }

    private mutating func cancelOnce() -> Int {
        var valence = [Int](repeating: 0, count: position.count)
        var faces = [[Int32]](repeating: [], count: position.count)
        var side: [Pair: Int32] = [:]
        for (f, quad) in quads.enumerated() {
            let n = quad.w < 0 ? 3 : 4
            for k in 0..<n {
                valence[Int(quad[k])] += 1
                faces[Int(quad[k])].append(Int32(f))
                side[Pair(a: quad[k], b: quad[(k + 1) % n])] = Int32(f)
            }
        }
        func free(_ v: Int32) -> Bool { hold[Int(v)] == .free }
        func cost(_ v: Int32, _ change: Int) -> Int { abs(valence[Int(v)] + change - 4) }
        func neighbors(_ v: Int32) -> Set<Int32> {
            var result = Set<Int32>()
            for f in faces[Int(v)] {
                let quad = quads[Int(f)], n = quad.w < 0 ? 3 : 4
                for k in 0..<n where quad[k] == v {
                    result.insert(quad[(k + 1) % n])
                    result.insert(quad[(k + n - 1) % n])
                }
            }
            return result
        }
        var touched = [Bool](repeating: false, count: position.count), removed = [Bool](repeating: false, count: quads.count)
        var made = 0

        // Turning an edge: quads (u, v, a, b) and (v, u, c, d) make the hexagon v a b u c d.
        for f in quads.indices where !removed[f] && quads[f].w >= 0 {
            for k in 0..<4 {
                let first = quads[f], u = first[k], v = first[(k + 1) & 3]
                guard u < v, free(u), free(v), !touched[Int(u)], !touched[Int(v)], let g = side[Pair(a: v, b: u)],
                      !removed[Int(g)], Int(g) != f, quads[Int(g)].w >= 0 else { continue }
                let second = quads[Int(g)], j = (0..<4).first { second[$0] == v && second[($0 + 1) & 3] == u }!
                let a = first[(k + 2) & 3], b = first[(k + 3) & 3], c = second[(j + 2) & 3], d = second[(j + 3) & 3]
                let ring = [v, a, b, u, c, d]
                guard Set(ring).count == 6, ring.allSatisfy({ !touched[Int($0)] }), valence[Int(u)] >= 4, valence[Int(v)] >= 4 else { continue }
                let before = cost(u, 0) + cost(v, 0)
                var best: (gain: Int, quads: [SIMD4<Int32>])?
                for (p, q) in [(a, c), (b, d)] where free(p) && free(q) && !neighbors(p).contains(q) {
                    let gain = before + cost(p, 0) + cost(q, 0) - cost(u, -1) - cost(v, -1) - cost(p, 1) - cost(q, 1)
                    guard gain > 0, gain > (best?.gain ?? 0) else { continue }
                    let turned = p == a ? [SIMD4(a, b, u, c), SIMD4(c, d, v, a)] : [SIMD4(b, u, c, d), SIMD4(d, v, a, b)]
                    // Each of the four vertices whose neighbors change goes to their middle.
                    var moved = position
                    for (x, lost, gained) in [(u, v, Int32(-1)), (v, u, -1), (p, -1, q), (q, -1, p)] {
                        var ring = neighbors(x)
                        ring.remove(lost)
                        if gained >= 0 { ring.insert(gained) }
                        moved[Int(x)] = ring.sorted().reduce(D3.zero) { $0 + position[Int($1)] } / Double(ring.count)
                    }
                    guard Self.squareness(turned, moved) <= Self.squareness([first, second], position) + 1e-9 else { continue }
                    best = (gain, turned)
                }
                guard let best else { continue }
                quads[f] = best.quads[0]
                quads[Int(g)] = best.quads[1]
                (lines[f], lines[Int(g)]) = (0, 0)
                for x in ring { touched[Int(x)] = true }
                made += 1
                break
            }
        }

        // Collapsing a quad across its diagonal: a and c become one vertex, b and d lose a face.
        for f in quads.indices where !removed[f] && quads[f].w >= 0 {
            let quad = quads[f]
            guard (0..<4).allSatisfy({ free(quad[$0]) && !touched[Int(quad[$0])] }) else { continue }
            for k in 0..<2 {
                let a = quad[k], b = quad[k + 1], c = quad[(k + 2) & 3], d = quad[(k + 3) & 3]
                guard valence[Int(b)] >= 4, valence[Int(d)] >= 4 else { continue }
                let merged = valence[Int(a)] + valence[Int(c)] - 2
                let gain = cost(a, 0) + cost(b, 0) + cost(c, 0) + cost(d, 0) - abs(merged - 4) - cost(b, -1) - cost(d, -1)
                guard gain > 0 else { continue }
                // The two fans may meet only at b and d.
                let around = neighbors(a), across = neighbors(c)
                guard !around.contains(c), around.intersection(across) == [b, d] else { continue }
                guard faces[Int(a)].allSatisfy({ $0 == Int32(f) || !faces[Int(c)].contains($0) }) else { continue }
                // Judge the quads around the merged vertex with it in the middle of its new neighbors.
                var moved = position, sum = D3.zero
                let ring = around.union(across).subtracting([a, c]).sorted()
                for x in ring { sum += position[Int(x)] }
                moved[Int(a)] = sum / Double(ring.count)
                let old = (faces[Int(a)] + faces[Int(c)]).map { quads[Int($0)] }
                let new = (faces[Int(a)] + faces[Int(c)]).filter { $0 != Int32(f) }.map { g -> SIMD4<Int32> in
                    var q = quads[Int(g)]
                    for i in 0..<4 where q[i] == c { q[i] = a }
                    return q
                }
                guard Self.squareness(new, moved) <= Self.squareness(old, position) + 1e-9 else { continue }
                position[Int(a)] = moved[Int(a)]
                for g in faces[Int(c)] where g != Int32(f) {
                    for i in 0..<4 where quads[Int(g)][i] == c { quads[Int(g)][i] = a }
                }
                removed[f] = true
                for x in [a, b, c, d] { touched[Int(x)] = true }
                for x in ring { touched[Int(x)] = true }
                made += 1
                break
            }
        }
        if removed.contains(true) {
            let kept = quads.indices.filter { !removed[$0] }
            quads = kept.map { quads[$0] }
            lines = kept.map { lines[$0] }
        }
        return made
    }

    /// The worst corner of some faces, as its distance from a right angle in radians.
    private static func squareness(_ faces: [SIMD4<Int32>], _ position: [D3]) -> Double {
        var worst = 0.0
        for quad in faces {
            let n = quad.w < 0 ? 3 : 4
            for k in 0..<n {
                let p = position[Int(quad[k])]
                let a = QuadMath.unit(position[Int(quad[(k + 1) % n])] - p), b = QuadMath.unit(position[Int(quad[(k + n - 1) % n])] - p)
                worst = max(worst, abs(acos(max(-1, min(1, QuadMath.dot(a, b)))) - .pi / 2))
            }
        }
        return worst
    }

    /// Drop vertices no face uses any more, keeping the order of the rest.
    private mutating func dropUnused() {
        var used = [Bool](repeating: false, count: position.count)
        for quad in quads { for k in 0..<4 where quad[k] >= 0 { used[Int(quad[k])] = true } }
        var map = [Int32](repeating: -1, count: position.count), next: Int32 = 0
        for v in position.indices where used[v] {
            map[v] = next
            next += 1
        }
        for f in quads.indices { for k in 0..<4 where quads[f][k] >= 0 { quads[f][k] = map[Int(quads[f][k])] } }
        let kept = position.indices.filter { used[$0] }
        position = kept.map { position[$0] }
        hold = kept.map { hold[$0] }
        triangle = kept.map { triangle[$0] }
    }
}
