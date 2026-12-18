import Foundation

/// Edits that keep a spline valid. Inserting a point, splitting, reversing
/// and joining at a shared point leave a Bézier or poly curve exactly where it
/// was; removing a point refits its neighbours' handles to stay close to the
/// old shape. A NURBS curve has generated knots, so an inserted control point
/// changes it near the insertion.
public extension Spline {
    /// The same curve run the other way: points reversed, handles swapped.
    func reversed() -> Spline {
        var copy = self
        copy.points = points.reversed().map { p in
            var q = p
            q.handleIn = p.handleOut
            q.handleOut = p.handleIn
            return q
        }
        if isClosed, copy.points.count > 1 {
            // Keep the same first point on a closed curve.
            copy.points = [copy.points[copy.points.count - 1]] + copy.points.dropLast()
        }
        return copy
    }

    /// Store a point's effective handles, so later edits elsewhere cannot move them.
    /// Auto handles become aligned ones, vector handles free ones.
    func freezing(_ indices: [Int]) -> Spline {
        guard type == .bezier else { return self }
        var copy = self
        for i in indices where points.indices.contains(i) {
            let kind = points[i].kind
            guard kind == .auto || kind == .vector || points[i].handleIn == nil || points[i].handleOut == nil else { continue }
            let (a, b) = handles(at: i)
            copy.points[i].handleIn = a
            copy.points[i].handleOut = b
            copy.points[i].handle = kind == .auto ? .aligned : kind == .vector ? .free : kind
        }
        return copy
    }

    /// Switch a point's handle kind. Aligned and free keep the handles on show; auto and vector compute theirs.
    func settingHandle(_ kind: SplineHandle, at i: Int) throws -> Spline {
        guard type == .bezier else { throw ModelingError("Only Bézier splines have handle kinds") }
        try check(point: i)
        var copy = kind == .aligned || kind == .free ? freezing([i]) : self
        copy.points[i].handle = kind
        if kind == .auto || kind == .vector {
            copy.points[i].handleIn = nil
            copy.points[i].handleOut = nil
        }
        if kind == .aligned, let out = copy.points[i].handleOut, let back = copy.points[i].handleIn, length(out) > 0 {
            copy.points[i].handleIn = -normalized(out) * length(back)
        }
        return copy
    }

    internal func check(point i: Int) throws {
        guard points.indices.contains(i) else { throw ModelingError("No point \(i); the spline has \(points.count)") }
    }

    /// Insert a point on the curve at parameter `t` without changing its shape
    /// (Bézier and poly), returning the new spline and the new point's index.
    func inserting(at t: Double) throws -> (spline: Spline, index: Int) {
        let curve = SplineCurve(self)
        guard t.isFinite, t > 0, t < Double(curve.spans) else {
            throw ModelingError("Insert within the curve, at a parameter between 0 and \(curve.spans)")
        }
        let k = min(Int(t.rounded(.down)), curve.spans - 1), s = t - Double(k), n = points.count
        guard s > 1e-9, s < 1 - 1e-9 else { throw ModelingError("A point is already there") }
        var copy = self
        let next = (k + 1) % n
        switch type {
        case .poly:
            copy.points.insert(SplinePoint(V3(curve.point(t))), at: k + 1)
        case .nurbs:
            // Place a new control point where the curve passes, between its neighbours.
            var p = SplinePoint(V3(curve.point(t)))
            let (r, tilt) = curve.radiusAndTilt(t)
            if points.contains(where: { $0.radius != nil }) { p.radius = Float(r) }
            if points.contains(where: { $0.tilt != nil }) { p.tilt = Float(tilt) }
            let at = min(k + degree / 2 + 1, n)
            copy.points.insert(p, at: at)
            try copy.validate()
            return (copy, at)
        case .bezier:
            copy = freezing([k - 1, k, next, k + 2].map { isClosed ? ($0 + n) % n : $0 })
            let a = D3(points[k].position), b = a + D3(copy.points[k].handleOut ?? .zero)
            let d = D3(points[next].position), c = d + D3(copy.points[next].handleIn ?? .zero)
            func mix(_ u: D3, _ v: D3) -> D3 { u + (v - u) * s }
            let q0 = mix(a, b), q1 = mix(b, c), q2 = mix(c, d), r0 = mix(q0, q1), r1 = mix(q1, q2), m = mix(r0, r1)
            copy.points[k].handleOut = V3(q0 - a)
            copy.points[next].handleIn = V3(q2 - d)
            var point = SplinePoint(V3(m), in: V3(r0 - m), out: V3(r1 - m), handle: .aligned)
            let (r, tilt) = curve.radiusAndTilt(t)
            if points.contains(where: { $0.radius != nil }) { point.radius = Float(r) }
            if points.contains(where: { $0.tilt != nil }) { point.tilt = Float(tilt) }
            copy.points.insert(point, at: k + 1)
        }
        if type == .poly {
            let (r, tilt) = curve.radiusAndTilt(t)
            if points.contains(where: { $0.radius != nil }) { copy.points[k + 1].radius = Float(r) }
            if points.contains(where: { $0.tilt != nil }) { copy.points[k + 1].tilt = Float(tilt) }
        }
        try copy.validate()
        return (copy, k + 1)
    }

    /// Remove a point. On a Bézier spline the handles either side are refitted
    /// to follow the two spans it joined as closely as one span can.
    func removing(_ i: Int) throws -> Spline {
        try check(point: i)
        guard points.count > (isClosed ? 3 : 2) else { throw ModelingError("A spline needs at least \(isClosed ? 3 : 2) points") }
        let n = points.count
        guard type == .bezier, let before = neighbour(i, -1), let after = neighbour(i, 1) else {
            var copy = self
            copy.points.remove(at: i)
            if type == .nurbs, (order ?? 4) > copy.points.count { copy.order = copy.points.count }
            try copy.validate()
            return copy
        }
        let curve = SplineCurve(self)
        let start = Double(isClosed ? (i + n - 1) % n : i - 1)
        var samples: [D3] = []
        for j in 0...32 { samples.append(curve.point(start + 2 * Double(j) / 32)) }
        let frozen = freezing([before, after])
        var copy = frozen
        let a = D3(points[before].position), d = D3(points[after].position)
        let leave = D3(frozen.points[before].handleOut ?? .zero), arrive = D3(frozen.points[after].handleIn ?? .zero)
        func unit(_ v: D3, _ fallback: D3) -> D3 { let l = (v * v).sum().squareRoot(); return l > 0 ? v / l : fallback }
        let chord = d - a
        let t1 = unit(leave, unit(chord, D3(1, 0, 0))), t2 = unit(arrive, unit(-chord, D3(-1, 0, 0)))
        // One span from a to d along the kept tangents: least-squares handle lengths.
        var u = [0.0]
        for j in 1..<samples.count { u.append(u[j - 1] + ((samples[j] - samples[j - 1]) * (samples[j] - samples[j - 1])).sum().squareRoot()) }
        u = u.map { $0 / max(u[u.count - 1], 1e-30) }
        var c00 = 0.0, c01 = 0.0, c11 = 0.0, x0 = 0.0, x1 = 0.0
        for j in samples.indices {
            let s = u[j], r = 1 - s, b0 = r * r * r, b1 = 3 * s * r * r, b2 = 3 * s * s * r, b3 = s * s * s
            let a1 = t1 * b1, a2 = t2 * b2, rest = samples[j] - (a * (b0 + b1) + d * (b2 + b3))
            c00 += (a1 * a1).sum(); c01 += (a1 * a2).sum(); c11 += (a2 * a2).sum()
            x0 += (a1 * rest).sum(); x1 += (a2 * rest).sum()
        }
        let det = c00 * c11 - c01 * c01, span = (chord * chord).sum().squareRoot()
        var l1 = det != 0 ? (x0 * c11 - x1 * c01) / det : span / 3
        var l2 = det != 0 ? (c00 * x1 - c01 * x0) / det : span / 3
        if !(l1 > 0 && l2 > 0 && l1.isFinite && l2.isFinite) { l1 = span / 3; l2 = span / 3 }
        let outLength = Float(l1), inLength = Float(l2)
        copy.points[before].handleOut = V3(t1) * outLength
        copy.points[after].handleIn = V3(t2) * inLength
        if copy.points[before].handle == .aligned, let back = copy.points[before].handleIn {
            copy.points[before].handleIn = -V3(t1) * length(back)
        }
        if copy.points[after].handle == .aligned, let out = copy.points[after].handleOut {
            copy.points[after].handleOut = -V3(t2) * length(out)
        }
        copy.points.remove(at: i)
        try copy.validate()
        return copy
    }

    /// Cut at point `i`. An open spline becomes two that share the point; a
    /// closed one opens there, starting and ending on it.
    func splitting(at i: Int) throws -> [Spline] {
        try check(point: i)
        let frozen = freezing(Array(points.indices))
        if isClosed {
            var open = frozen
            open.closed = nil
            open.points = Array(frozen.points[i...] + frozen.points[..<i]) + [frozen.points[i]]
            if type == .nurbs { open.knots = .clamped }
            try open.validate()
            return [open]
        }
        guard i > 0, i < points.count - 1 else { throw ModelingError("Split at an inner point; point \(i) is an end") }
        var first = frozen, second = frozen
        first.points = Array(frozen.points[...i])
        second.points = Array(frozen.points[i...])
        if type == .nurbs {
            first.order = min(order ?? 4, first.points.count)
            second.order = min(order ?? 4, second.points.count)
        }
        try first.validate("The first piece")
        try second.validate("The second piece")
        return [first, second]
    }

    /// Join `other` after this spline, reversing either one so the nearest ends
    /// meet. Ends at the same place become one point. Both must be open and of one kind.
    func joined(_ other: Spline) throws -> Spline {
        guard !isClosed, !other.isClosed else { throw ModelingError("Only open splines can be joined") }
        guard type == other.type else { throw ModelingError("Join splines of the same kind (\(type.rawValue) and \(other.type.rawValue))") }
        let pairs: [(Spline, Spline)] = [(self, other), (self, other.reversed()), (reversed(), other), (reversed(), other.reversed())]
        let gaps = pairs.map { length($0.0.points[$0.0.points.count - 1].position - $0.1.points[0].position) }
        let best = gaps.indices.min { gaps[$0] < gaps[$1] }!
        var a = pairs[best].0.freezing(Array(points.indices)), b = pairs[best].1.freezing(Array(other.points.indices))
        if gaps[best] <= 1e-6 * max(1, length(a.points[a.points.count - 1].position)) {
            let end = a.points.removeLast()
            b.points[0].handleIn = end.handleIn
            if let back = b.points[0].handleIn, let out = b.points[0].handleOut, length(back) > 0, length(out) > 0,
               dot(normalized(back), normalized(out)) > -0.9999 { b.points[0].handle = .free }
        }
        a.points += b.points
        try a.validate("The joined spline")
        return a
    }

    /// Close an open spline. If its ends are at the same place they become one point.
    func closing() throws -> Spline {
        guard !isClosed else { return self }
        var copy = freezing([0, points.count - 1])
        if points.count > 3, length(points[0].position - points[points.count - 1].position) <= 1e-6 {
            let end = copy.points.removeLast()
            copy.points[0].handleIn = end.handleIn
        }
        copy.closed = true
        if type == .nurbs { copy.knots = nil }
        try copy.validate()
        return copy
    }

    /// Open a closed spline by dropping the span from its last point back to its first.
    /// The other spans keep their shape. Use split at a point to cut it open there instead.
    func opening() throws -> Spline {
        guard isClosed else { return self }
        var copy = freezing([0, points.count - 1])
        copy.closed = nil
        if type == .nurbs { copy.knots = nil }
        try copy.validate()
        return copy
    }

    /// Round the corner at point `i` with a circular arc of `radius` meters,
    /// shrunk if the spans beside it are too short. Poly splines become Bézier ones.
    func filleting(at i: Int, radius: Float) throws -> Spline {
        try check(point: i)
        guard radius.isFinite, radius > 0, radius <= 1e6 else { throw ModelingError("Fillet radius must be positive meters") }
        guard type != .nurbs else { throw ModelingError("Fillets need a Bézier or poly spline") }
        guard isClosed || (i > 0 && i < points.count - 1) else { throw ModelingError("Point \(i) is an end, not a corner") }
        var base = self
        if type == .poly {
            base.kind = nil
            for j in base.points.indices { base.points[j].handle = .vector }
        }
        base = base.freezing(Array(base.points.indices))
        let (back, ahead) = base.handles(at: i)
        guard length(back) > 0, length(ahead) > 0 else { throw ModelingError("Point \(i) has no direction to round") }
        let turn = acos(min(1, max(-1, Double(dot(normalized(-back), normalized(ahead))))))
        guard turn > 1e-4 else { throw ModelingError("Point \(i) is not a corner") }
        guard turn < .pi - 1e-3 else { throw ModelingError("The curve doubles back at point \(i); a fillet cannot round it") }
        let n = base.points.count, curve = SplineCurve(base), table = curve.lengthTable()
        func distance(at t: Double) -> Double { table.s[table.t.firstIndex { $0 >= t - 1e-12 } ?? 0] }
        let total = table.s[table.s.count - 1], here = distance(at: Double(i))
        let before = i == 0 ? total - distance(at: Double(n - 1)) : here - distance(at: Double(i - 1))
        let after = distance(at: Double(i + 1)) - here
        let reach = min(Double(radius) * tan(turn / 2), 0.49 * min(before, after))
        guard reach > 0 else { throw ModelingError("The spans beside point \(i) are too short to round") }
        let tAfter = curve.parameters(atDistances: [here + reach], table: table)[0]
        let tBefore = curve.parameters(atDistances: [i == 0 ? total - reach : here - reach], table: table)[0]
        // Split after the corner first: spans before it keep their numbers, except the closing span of a loop.
        var (result, afterIndex) = try base.inserting(at: tAfter)
        let (split, beforeIndex) = try result.inserting(at: i == 0 ? tBefore + 1 : tBefore)
        result = split
        var corner = i
        if i > 0 {
            corner += 1
            afterIndex += 1
        }
        let a = result.points[beforeIndex].position, b = result.points[afterIndex].position
        let ta = result.tangent(at: Double(beforeIndex)), tb = result.tangent(at: Double(afterIndex))
        let bend = acos(min(1, max(-1, Double(dot(ta, tb)))))
        let arc = bend > 1e-6 ? Double(length(b - a)) / (2 * sin(bend / 2)) : 0
        let handle = Float(bend > 1e-6 ? 4.0 / 3.0 * tan(bend / 4) * arc : Double(length(b - a)) / 3)
        result.points[beforeIndex].handleOut = ta * handle
        result.points[beforeIndex].handle = .aligned
        result.points[afterIndex].handleIn = -tb * handle
        result.points[afterIndex].handle = .aligned
        result.points.remove(at: corner)
        try result.validate()
        return result
    }

    /// A Bézier spline `distance` meters to the left of this one in the XY
    /// plane (right when negative), within `tolerance` meters. Corners on the
    /// outside are rounded; loops the offset makes on the inside are cut away.
    func offset(by distance: Float, tolerance: Float = 0.0005) throws -> Spline {
        guard distance.isFinite, abs(distance) <= 1e6 else { throw ModelingError("Offset distance must be finite meters") }
        guard tolerance.isFinite, tolerance > 0 else { throw ModelingError("Offset tolerance must be positive") }
        let samples = SplineCurve(self).samples(SplineResolution(error: max(tolerance / 4, 1e-7)))
        guard samples.allSatisfy({ abs($0.position.z - samples[0].position.z) <= 1e-6 * max(1, abs(samples[0].position.z)) }) else {
            throw ModelingError("Offset works in the XY plane; this spline leaves it")
        }
        let d = Double(distance), z = samples[0].position.z
        var path: [D2] = [], corners: [Bool] = []
        let count = samples.count - (isClosed ? 1 : 0)
        for k in 0..<count {
            let s = samples[k]
            let p = D2(s.position.x, s.position.y)
            let normal = { (t: D3) in D2(-t.y, t.x) / max(1e-30, (t.x * t.x + t.y * t.y).squareRoot()) }
            if s.corner {
                // Tangents either side of the corner.
                let before = samples[(k + count - 1) % count].position, after = samples[(k + 1) % count].position
                let t1 = D3(s.position.x - before.x, s.position.y - before.y, 0), t2 = D3(after.x - s.position.x, after.y - s.position.y, 0)
                let n1 = normal(t1), n2 = normal(t2)
                let turn = t1.x * t2.y - t1.y * t2.x
                if turn * d < 0 {
                    // Outside of the turn: an arc from one offset to the other.
                    let a0 = atan2(n1.y, n1.x)
                    var sweep = atan2(n2.y, n2.x) - a0
                    while sweep > .pi { sweep -= 2 * .pi }
                    while sweep < -.pi { sweep += 2 * .pi }
                    let steps = max(2, Int((abs(sweep) / (.pi / 16)).rounded(.up)))
                    for j in 0...steps {
                        let a = a0 + sweep * Double(j) / Double(steps)
                        path.append(p + D2(cos(a), sin(a)) * d)
                        corners.append(j == 0 || j == steps)
                    }
                } else {
                    path.append(p + n1 * d)
                    corners.append(true)
                    path.append(p + n2 * d)
                    corners.append(true)
                }
            } else {
                path.append(p + normal(s.tangent) * d)
                corners.append(false)
            }
        }
        let cleaned = PlanarLoops.removingLoops(path, corners: corners, closed: isClosed)
        guard cleaned.points.count >= (isClosed ? 3 : 2) else { throw ModelingError("The offset of \(distance) m leaves nothing of this spline") }
        let fitted = SplineFit.fit(cleaned.points.map { D3($0.x, $0.y, z) }, corners: cleaned.corners, tolerance: Double(tolerance),
                                   closed: isClosed)
        var result = Spline(.bezier, points: fitted, closed: isClosed)
        if result.points.count < (isClosed ? 3 : 2) { result.points = cleaned.points.prefix(3).map { SplinePoint(V3(Float($0.x), Float($0.y), Float(z))) } }
        try result.validate("The offset spline")
        return result
    }
}
