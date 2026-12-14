import Foundation

/// A polyline or Catmull-Rom spline through points, measured by arc length
/// so a point can be found at any distance along it.
struct RecipePath {
    let points: [D3]
    let lengths: [Double]
    let closed: Bool
    var total: Double { lengths.last ?? 0 }

    init(_ control: [D3], spline: Bool, closed: Bool) {
        self.closed = closed
        var dense: [D3] = []
        let n = control.count
        let segments = closed ? n : n - 1
        func at(_ i: Int) -> D3 { closed ? control[((i % n) + n) % n] : control[min(n - 1, max(0, i))] }
        for s in 0..<max(0, segments) {
            let p0 = at(s - 1), p1 = at(s), p2 = at(s + 1), p3 = at(s + 2)
            let steps = spline ? 32 : 1
            for k in 0..<steps {
                let u = Double(k) / Double(steps)
                if !spline { dense.append(p1); continue }
                let u2 = u * u, u3 = u2 * u
                let a = p1 * 2, b = p2 - p0, c = p0 * 2 - p1 * 5 + p2 * 4 - p3, d = p1 * 3 - p0 - p2 * 3 + p3
                dense.append((a + b * u + c * u2 + d * u3) * 0.5)
            }
        }
        dense.append(closed ? control[0] : control[n - 1])
        var lengths = [0.0]
        for i in 1..<dense.count {
            let d = dense[i] - dense[i - 1]
            lengths.append(lengths[i - 1] + (d * d).sum().squareRoot())
        }
        points = dense
        self.lengths = lengths
    }

    /// The point at a distance along the path, wrapped on a closed path.
    func point(at distance: Double) -> D3 {
        guard total > 0 else { return points[0] }
        var s = distance
        if closed { s -= total * (s / total).rounded(.down) } else { s = min(total, max(0, s)) }
        var lo = 0, hi = lengths.count - 1
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if lengths[mid] <= s { lo = mid } else { hi = mid }
        }
        let span = lengths[hi] - lengths[lo]
        let u = span > 0 ? (s - lengths[lo]) / span : 0
        return points[lo] + (points[hi] - points[lo]) * u
    }
}

/// Yaw, pitch and roll of a facing direction in the entity convention:
/// yaw 0 faces +Z, positive pitch looks down.
func facingAngles(_ d: D3) -> (yaw: Double, pitch: Double) {
    let n = (d * d).sum().squareRoot()
    guard n > 1e-12 else { return (0, 0) }
    let u = d / n
    return (atan2(-u.x, u.z), -asin(min(1, max(-1, u.y))))
}

/// Remove 2π jumps so an angle channel turns continuously.
func unwrapped(_ angles: [Double]) -> [Double] {
    var out = angles
    for i in out.indices.dropFirst() {
        var a = out[i]
        while a - out[i - 1] > .pi { a -= 2 * .pi }
        while a - out[i - 1] < -.pi { a += 2 * .pi }
        out[i] = a
    }
    return out
}

extension TrackRecipe {
    /// Rows for a property from positions per tick: the positions themselves
    /// for position-like paths, or the facing along them for angles.
    func placed(_ positions: [D3], facing: [D3], roll: [Double]? = nil, _ context: RecipeContext) -> [[Double]] {
        let angles = facing.map(facingAngles)
        let yaw = unwrapped(angles.map(\.yaw)), pitch = angles.map(\.pitch)
        return positions.indices.map { i in
            switch context.path {
            case "yaw": return [yaw[i]]
            case "pitch": return [pitch[i]]
            case "roll": return [roll?[i] ?? context.base[i][0]]
            case "rotation": return [yaw[i], pitch[i], roll?[i] ?? context.base[i][2]]
            default:
                let p = positions[i]
                return context.channels == 3 ? [p.x, p.y, p.z] : [p.y]
            }
        }
    }

    /// Follow a path at constant speed or eased over the duration. Angle
    /// paths face along it, with banking into turns.
    func pathValues(_ context: RecipeContext) throws -> [[Double]] {
        guard let raw = points, raw.count >= 2, raw.allSatisfy({ $0.count == 3 && $0.allSatisfy(\.isFinite) }) else {
            throw RecipeError("path needs at least two [x,y,z] points")
        }
        let path = RecipePath(raw.map { D3($0[0], $0[1], $0[2]) }, spline: (spline ?? "catmullRom") != "linear", closed: closed ?? false)
        let span = max(1e-6, duration ?? ((context.ticks.last ?? 0) - (start ?? context.ticks.first ?? 0)))
        let curve = easing.flatMap(CurveEasing.init(rawValue:))
        let lift = height ?? 0
        let positions: [D3] = context.ticks.map { t in
            let tau = local(t, context)
            let s: Double
            if let speed { s = speed * tau / 60 } else {
                let x = min(1, tau / span)
                s = path.total * (curve.map { $0(x) } ?? x)
            }
            var p = path.point(at: s)
            if ground ?? false { p.y = (context.ground(p.x, p.z) ?? 0) + lift } else { p.y += lift }
            return p
        }
        let facing = positions.indices.map { i -> D3 in
            let a = positions[max(0, i - 1)], b = positions[min(positions.count - 1, i + 1)]
            let d = b - a
            return (d * d).sum() > 1e-14 ? d : D3(0, 0, 1)
        }
        // Bank by the turn rate: roll = bank × yaw rate (rad/s), clamped.
        let yaw = unwrapped(facing.map { facingAngles($0).yaw })
        let limit = maxBank ?? 0.6, factor = bank ?? 0
        var held = facing
        for i in held.indices.dropFirst() where (facing[i] * facing[i]).sum() <= 1e-14 { held[i] = held[i - 1] }
        let roll: [Double] = yaw.indices.map { i in
            let a = yaw[max(0, i - 1)], b = yaw[min(yaw.count - 1, i + 1)]
            let dt = (context.ticks[min(yaw.count - 1, i + 1)] - context.ticks[max(0, i - 1)]) / 60
            return dt > 0 ? min(limit, max(-limit, factor * (b - a) / dt)) : 0
        }
        return placed(positions, facing: held, roll: roll, context)
    }

    /// A circle about a point or an entity (`orbit`), or a spin in place
    /// (`turntable`). Angles face the centre or along the circle.
    func orbitValues(_ context: RecipeContext) throws -> [[Double]] {
        let span = max(1e-6, duration ?? ((context.ticks.last ?? 0) - (start ?? context.ticks.first ?? 0)))
        func theta(_ t: Double) -> Double {
            let tau = local(t, context)
            return (angle ?? 0) + (rate.map { $0 * tau / 60 } ?? 2 * .pi * (turns ?? 1) * tau / span)
        }
        if kind == .turntable {
            return context.ticks.indices.map { i in
                var row = context.base[i]
                let yaw = theta(context.ticks[i])
                if context.path == "rotation" || context.path == "yaw" { row[0] = yaw } else { row = Array(repeating: yaw, count: context.channels) }
                return row
            }
        }
        let r = radius ?? 5, lift = height ?? 0
        var centers: [D3] = []
        for t in context.ticks {
            if let entity {
                guard let p = context.position(entity, t) else { throw RecipeError("No entity named '\(entity)' to orbit") }
                centers.append(p)
            } else {
                let c = center ?? [0, 0, 0]
                centers.append(D3(c[0], c.count > 1 ? c[1] : 0, c.count > 2 ? c[2] : 0))
            }
        }
        let positions = context.ticks.indices.map { i -> D3 in
            let a = theta(context.ticks[i])
            return centers[i] + D3(r * sin(a), lift, r * cos(a))
        }
        let facing = positions.indices.map { i -> D3 in
            if face == "tangent" {
                let a = theta(context.ticks[i]), sign = (rate ?? turns ?? 1) >= 0 ? 1.0 : -1.0
                return D3(cos(a), 0, -sin(a)) * sign
            }
            return centers[i] - positions[i]
        }
        return placed(positions, facing: facing, context)
    }

    /// Exponential smoothing of a point series with a time constant in seconds.
    func lagged(_ points: [D3], ticks: [Double], seconds: Double) -> [D3] {
        guard seconds > 0, var x = points.first else { return points }
        return points.indices.map { i in
            if i > 0 {
                let k = 1 - exp(-(ticks[i] - ticks[i - 1]) / 60 / seconds)
                x += (points[i] - x) * k
            }
            return x
        }
    }

    /// Where an aim recipe looks: an entity (raised by `height`) or the point `at`.
    func aimPoints(_ context: RecipeContext) throws -> [D3] {
        try context.ticks.map { t in
            if let entity {
                guard let p = context.position(entity, t) else { throw RecipeError("No entity named '\(entity)' to aim at") }
                return p + D3(0, height ?? 0, 0)
            }
            guard let at, at.count == 3 else { throw RecipeError("lookAt needs entity or at [x,y,z]") }
            return D3(at[0], at[1], at[2])
        }
    }

    /// Turn towards an entity or a point, with an optional lag in seconds.
    /// On the camera's `aim` path it writes the smoothed point itself.
    func lookValues(_ context: RecipeContext) throws -> [[Double]] {
        let goal = lagged(try aimPoints(context), ticks: context.ticks, seconds: lag ?? 0)
        if context.path == "aim" || context.path == "position" { return goal.map { [$0.x, $0.y, $0.z] } }
        let eyes = context.ticks.map { context.selfPosition($0) ?? D3(0, 0, 0) }
        return placed(eyes, facing: goal.indices.map { goal[$0] - eyes[$0] }, context)
    }
}
