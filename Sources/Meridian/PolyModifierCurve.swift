import Foundation

/// A smooth curve through given points: a centripetal Catmull–Rom spline,
/// which never loops or overshoots between close points, sampled densely and
/// measured by arc length. Frames are rotation-minimising, so nothing laid
/// along the curve twists unless asked to.
struct PathCurve {
    static let samplesPerSpan = 16
    let points: [D3]
    let lengths: [Double]
    let tangents: [D3]
    let sides: [D3]
    /// Arc length at each given point.
    let knots: [Double]
    var total: Double { lengths[lengths.count - 1] }

    /// `side` is the direction the first frame's side starts along, made square to the first tangent.
    init(_ given: [V3], side: D3, named what: String) throws {
        let p = given.map(D3.init)
        guard p.count >= 2 else { throw ModelingError("\(what) needs at least two points") }
        for k in 1..<p.count where ((p[k] - p[k - 1]) * (p[k] - p[k - 1])).sum() < 1e-24 {
            throw ModelingError("\(what) repeats point \(k)")
        }
        var dense: [D3] = [p[0]], knots: [Double] = [0]
        for k in 0..<(p.count - 1) {
            // Ends continue straight, so the first and last spans have a neighbour to bend toward.
            let a = k > 0 ? p[k - 1] : 2 * p[0] - p[1], b = p[k], c = p[k + 1], d = k + 2 < p.count ? p[k + 2] : 2 * c - b
            func gap(_ x: D3, _ y: D3) -> Double { max(1e-12, ((y - x) * (y - x)).sum().squareRoot().squareRoot()) }
            let t0 = 0.0, t1 = t0 + gap(a, b), t2 = t1 + gap(b, c), t3 = t2 + gap(c, d)
            for i in 1...Self.samplesPerSpan {
                let t = t1 + (t2 - t1) * Double(i) / Double(Self.samplesPerSpan)
                let a1 = a * ((t1 - t) / (t1 - t0)) + b * ((t - t0) / (t1 - t0))
                let a2 = b * ((t2 - t) / (t2 - t1)) + c * ((t - t1) / (t2 - t1))
                let a3 = c * ((t3 - t) / (t3 - t2)) + d * ((t - t2) / (t3 - t2))
                let b1 = a1 * ((t2 - t) / (t2 - t0)) + a2 * ((t - t0) / (t2 - t0))
                let b2 = a2 * ((t3 - t) / (t3 - t1)) + a3 * ((t - t1) / (t3 - t1))
                dense.append(i == Self.samplesPerSpan ? c : b1 * ((t2 - t) / (t2 - t1)) + b2 * ((t - t1) / (t2 - t1)))
            }
        }
        var lengths = [0.0]
        for k in 1..<dense.count {
            let d = dense[k] - dense[k - 1]
            lengths.append(lengths[k - 1] + (d * d).sum().squareRoot())
        }
        for k in 1..<p.count { knots.append(lengths[k * Self.samplesPerSpan]) }
        let t0 = dense[1] - dense[0]
        var start = side - t0 * ((side * t0).sum() / (t0 * t0).sum())
        if (start * start).sum() < 1e-12 { start = abs(t0.x) < 0.6 * (t0 * t0).sum().squareRoot() ? D3(1, 0, 0) : D3(0, 1, 0) }
        let frames = try transportedFrames(dense, side: start, named: what)
        points = dense
        self.lengths = lengths
        tangents = frames.map(\.0)
        sides = frames.map(\.1)
        self.knots = knots
    }

    /// Point, tangent and side at arc length `s`. Beyond either end the curve
    /// continues straight along its end tangent with the end frame.
    func sample(_ s: Double) -> (point: D3, tangent: D3, side: D3) {
        if s <= 0 { return (points[0] + tangents[0] * s, tangents[0], sides[0]) }
        if s >= total { let n = points.count - 1; return (points[n] + tangents[n] * (s - total), tangents[n], sides[n]) }
        var lo = 0, hi = lengths.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if lengths[mid] <= s { lo = mid } else { hi = mid }
        }
        let f = (s - lengths[lo]) / max(1e-300, lengths[hi] - lengths[lo])
        func unit(_ v: D3) -> D3 { v / max(1e-300, (v * v).sum().squareRoot()) }
        let t = unit(tangents[lo] * (1 - f) + tangents[hi] * f)
        var r = sides[lo] * (1 - f) + sides[hi] * f
        r = unit(r - t * (r * t).sum())
        return (points[lo] * (1 - f) + points[hi] * f, t, r)
    }

    /// A per-point value at arc length `s`, linear between the given points and held past the ends.
    func interpolate(_ values: [Float], at s: Double) -> Double {
        if s <= 0 { return Double(values[0]) }
        guard let k = knots.firstIndex(where: { $0 >= s }) else { return Double(values[values.count - 1]) }
        if k == 0 { return Double(values[0]) }
        let f = (s - knots[k - 1]) / max(1e-300, knots[k] - knots[k - 1])
        return Double(values[k - 1]) * (1 - f) + Double(values[k]) * f
    }
}

extension PolyMesh {
    /// Bend the selection along a path. The edit's `axis` (default x) is laid
    /// along the curve: with `keep` (default) one metre along the axis is one
    /// metre of path, starting from `pivot`; with `stretch` the selection's
    /// extent fills the whole path. The two other axes, measured from the line
    /// through `pivot` (default the selection's centre, at its low end), follow
    /// the curve's rotation-minimising frame, scaled by `radii` and twisted by
    /// `sweep` over the path. A straight path along the axis through the pivot
    /// leaves the mesh as it is.
    func curveDeformed(_ chosen: [Bool], _ edit: PolyEdit) throws -> PolyMesh {
        let k = ["x", "y", "z"].firstIndex(of: edit.axis ?? "x")!
        var a = D3.zero, b = D3.zero
        a[k] = 1
        b[(k + 1) % 3] = 1
        return try bent(chosen, along: edit.modifier.path!, axis: a, across: b, stretch: edit.mode == "stretch",
                        radii: edit.modifier.radii, twist: Double(edit.modifier.sweep ?? 0), pivot: edit.pivot)
    }

    func bent(_ chosen: [Bool], along path: [V3], axis a: D3, across b: D3, stretch: Bool, radii: [Float]?,
              twist: Double, pivot given: V3?) throws -> PolyMesh {
        let picked = chosen.indices.filter { chosen[$0] }
        guard !picked.isEmpty else { return self }
        let c = D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
        let along = picked.map { (D3(positions[$0]) * a).sum() }
        let lo = along.min()!, hi = along.max()!
        var pivot = D3(given ?? centroid(chosen))
        if given == nil { pivot += a * (lo - (pivot * a).sum()) }
        let curve = try PathCurve(path, side: b, named: "path")
        guard !stretch || hi > lo else { throw ModelingError("stretch needs a selection with extent along the axis") }
        var out = positions
        for (i, v) in picked.enumerated() {
            let d = D3(positions[v]) - pivot
            let s = stretch ? (along[i] - lo) / (hi - lo) * curve.total : (d * a).sum()
            var y = (d * b).sum(), z = (d * c).sum()
            let scale = radii.map { curve.interpolate($0, at: s) } ?? 1
            let angle = twist * min(1, max(0, s / max(curve.total, 1e-300)))
            (y, z) = (y * cos(angle) - z * sin(angle), y * sin(angle) + z * cos(angle))
            let (point, t, r) = curve.sample(s)
            let n = D3(t.y * r.z - t.z * r.y, t.z * r.x - t.x * r.z, t.x * r.y - t.y * r.x)
            out[v] = V3(point + (r * y + n * z) * scale)
        }
        return try moving(out)
    }

    /// Array with the modes and caps of the modifier lane: `fit` makes as many whole steps as
    /// fit in `length`; `path` makes as many as fit along `path` and bends the run along it;
    /// `startCap` and `endCap` add another asset one step before the first copy and one after
    /// the last. Welding by `amount` happens after the caps join.
    func arrayedModifier(_ edit: PolyEdit, inputs: PolyModifierInputs) throws -> PolyMesh {
        var plain = edit
        plain.modifier.length = nil
        plain.modifier.path = nil
        plain.modifier.startCap = nil
        plain.modifier.endCap = nil
        plain.amount = nil
        var curve: PathCurve?
        switch edit.mode {
        case "fit":
            plain.count = Int((Double(edit.modifier.length!) / Double(length(edit.offset!)) * (1 + 1e-6)).rounded(.down))
            plain.mode = nil
        case "path":
            if plain.offset == nil {
                let (low, high) = bounds
                plain.offset = V3(high.x - low.x, 0, 0)
                guard high.x > low.x else { throw ModelingError("array path needs an offset, or a mesh with width along x") }
            }
            curve = try PathCurve(edit.modifier.path!, side: D3(0, 1, 0), named: "array path")
            plain.count = Int((curve!.total / Double(length(plain.offset!)) * (1 + 1e-6)).rounded(.down))
            plain.mode = nil
        default: break
        }
        let count = plain.count ?? 1
        guard (1...256).contains(count) else {
            throw ModelingError("array \(edit.mode ?? "linear") needs \(count) copies; it makes 1...256, so lengthen the step")
        }
        var result = try arrayedStepped(plain)
        if edit.modifier.startCap != nil || edit.modifier.endCap != nil {
            var builder = PolyBuilder(result, faces: true)
            func place(_ name: String?, _ move: (V3) -> V3) throws {
                guard let name else { return }
                let cap = try inputs.operand(named: name), base = builder.positions.count
                builder.positions += cap.positions.map(move)
                for e in 0..<cap.edgeCount where cap.creases[e] != 0 || cap.sharp[e] {
                    let (x, y) = cap.edgeVertices(e)
                    builder.setFlag(base + x, base + y, EdgeFlags(crease: cap.creases[e], sharp: cap.sharp[e]))
                }
                for f in 0..<cap.faceCount { builder.copy(f, of: cap) { base + $0 } }
            }
            let step = arrayStep(plain)
            try place(edit.modifier.startCap) { step.inverse($0) }
            try place(edit.modifier.endCap) { p in (0..<count).reduce(p) { q, _ in step.forward(q) } }
            result = try builder.build(keepingUnused: true)
        }
        if let threshold = edit.amount, threshold > 0 {
            let open = (0..<result.vertexCount).map { result.isBoundary(vertex: $0) }
            result = try result.remapped(result.weldMap(open, threshold: threshold), positions: result.positions)
        }
        guard curve != nil, let offset = plain.offset else { return result }
        let a = D3(normalized(offset))
        var b = D3(0, 1, 0) - a * a.y
        if (b * b).sum() < 1e-6 { b = D3(0, 0, 1) - a * a.z }
        b /= (b * b).sum().squareRoot()
        // The first copy's low end, on its centre line, meets the path's start.
        var pivot = D3(centroid([Bool](repeating: true, count: vertexCount)))
        let low = positions.map { (D3($0) * a).sum() }.min() ?? 0
        pivot += a * (low - (pivot * a).sum())
        return try result.bent([Bool](repeating: true, count: result.vertexCount), along: edit.modifier.path!, axis: a, across: b,
                               stretch: false, radii: nil, twist: 0, pivot: V3(pivot))
    }

    /// The step an array applies per copy, and its inverse.
    func arrayStep(_ edit: PolyEdit) -> (forward: (V3) -> V3, inverse: (V3) -> V3) {
        let pivot = edit.pivot ?? .zero, scale = edit.scale ?? V3(repeating: 1)
        let angles = edit.rotation ?? .zero, offset = edit.offset ?? .zero
        var axis = V3.zero, angle: Float = 0
        if edit.mode == "radial" {
            axis[["x", "y", "z"].firstIndex(of: edit.axis ?? "y")!] = 1
            let sweep = edit.modifier.sweep ?? 2 * .pi, count = Float(edit.count ?? 1)
            angle = abs(abs(sweep) - 2 * .pi) < 1e-5 ? sweep / count : sweep / max(1, count - 1)
        }
        let forward: (V3) -> V3 = { p in
            let q = rotate((p - pivot) * scale, by: angles)
            return pivot + (angle == 0 ? q : rotate(q, about: axis, angle: angle)) + offset
        }
        let inverse: (V3) -> V3 = { p in
            var q = p - offset - pivot
            if angle != 0 { q = rotate(q, about: axis, angle: -angle) }
            q = rotate(rotate(rotate(q, about: V3(0, 0, 1), angle: -angles.z), about: V3(0, 1, 0), angle: -angles.y),
                       about: V3(1, 0, 0), angle: -angles.x)
            return pivot + q / scale
        }
        return (forward, inverse)
    }
}
