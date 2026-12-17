import Foundation

/// Camera recipes: follow or lead a subject and keep it framed, and rack
/// focus between subjects. They write the sequence camera's `position`,
/// `aim` and `lens.focusDistance` tracks, so the result is ordinary keys.
extension TrackRecipe {
    /// The subject's point per tick, raised by `height` (default 1 m), led
    /// ahead by its velocity times `lead` seconds and smoothed by `lag`.
    func subjectPoints(_ context: RecipeContext) throws -> (points: [D3], heading: [D3]) {
        guard let entity else { throw RecipeError("frame needs entity, the subject to keep in shot") }
        let raw = try context.ticks.map { t -> D3 in
            guard let p = context.position(entity, t) else { throw RecipeError("No entity named '\(entity)' to frame") }
            return p + D3(0, height ?? 1, 0)
        }
        var heading: [D3] = []
        var last = D3(0, 0, 1)
        for i in raw.indices {
            var d = raw[min(raw.count - 1, i + 1)] - raw[max(0, i - 1)]
            d.y = 0
            if (d * d).sum() > 1e-10 { last = d / (d * d).sum().squareRoot() }
            heading.append(last)
        }
        let led = raw.indices.map { i -> D3 in
            guard let lead, raw.count > 1 else { return raw[i] }
            let a = max(0, i - 1), b = min(raw.count - 1, i + 1)
            let dt = (context.ticks[b] - context.ticks[a]) / 60
            return dt > 0 ? raw[i] + (raw[b] - raw[a]) * (lead / dt) : raw[i]
        }
        return (lagged(led, ticks: context.ticks, seconds: lag ?? 0), lagged(heading, ticks: context.ticks, seconds: lag ?? 0))
    }

    /// On `position`: stay `distance` behind the subject's heading, `side`
    /// to its right and `elevation` above its point (or at the fixed world
    /// offset `center`). On `aim`: look so the subject sits at `screen`
    /// [u, v] (0...1 from the top left), such as [0.333, 0.4] for the left
    /// third with headroom. The aim reads the camera's own position track.
    func frameValues(_ context: RecipeContext) throws -> [[Double]] {
        let (points, heading) = try subjectPoints(context)
        let up = D3(0, 1, 0)
        if context.path == "position" {
            return points.indices.map { i in
                let h = heading[i] / max(1e-9, (heading[i] * heading[i]).sum().squareRoot())
                let right = cross3(h, up)
                let p: D3
                if let c = center, c.count == 3 { p = points[i] + D3(c[0], c[1], c[2]) }
                else { p = points[i] - h * (distance ?? 4) + right * (side ?? 0) + up * (elevation ?? 0.6) }
                return [p.x, p.y, p.z]
            }
        }
        guard context.path == "aim" else { throw RecipeError("frame writes the camera's position or aim") }
        let s = screen ?? [0.5, 0.45]
        let fov = fovY ?? context.fovY, aspect = 16.0 / 9
        let tv = tan(fov / 2), th = tv * aspect
        let alpha = atan((2 * s[0] - 1) * th), beta = atan((1 - 2 * (s.count > 1 ? s[1] : 0.5)) * tv)
        return context.ticks.indices.map { i in
            let eye = context.camera(context.ticks[i]) ?? (points[i] - D3(0, 0, 4))
            var d = points[i] - eye
            let n = (d * d).sum().squareRoot()
            guard n > 1e-9 else { return [points[i].x, points[i].y, points[i].z] }
            d /= n
            var right = cross3(d, up)
            let rn = (right * right).sum().squareRoot()
            right = rn > 1e-9 ? right / rn : D3(-1, 0, 0)
            var aim = d * cos(alpha) - right * sin(alpha)
            let level = cross3(right, aim)
            aim = aim * cos(beta) - level * sin(beta)
            let a = eye + aim * n
            return [a.x, a.y, a.z]
        }
    }

    /// Focus distance from the camera to each subject in turn. Each subject
    /// takes over at its tick, blending over `duration` ticks (default 20).
    func focusValues(_ context: RecipeContext) throws -> [[Double]] {
        guard let subjects = subjects?.sorted(by: { $0.tick < $1.tick }), !subjects.isEmpty else {
            throw RecipeError("focus needs subjects [{entity, tick}]")
        }
        let blendTicks = max(1e-6, duration ?? 20)
        func distance(_ subject: FocusSubject, _ t: Double) throws -> Double {
            guard let p = context.position(subject.entity, t) else { throw RecipeError("No entity named '\(subject.entity)' to focus on") }
            let eye = context.camera(t) ?? D3(0, 0, 0)
            let d = p + D3(0, height ?? 1, 0) - eye
            return max(0.01, (d * d).sum().squareRoot())
        }
        return try context.ticks.map { t in
            var current = try distance(subjects[0], t)
            for k in 1..<subjects.count where t > subjects[k].tick {
                let u = min(1, (t - subjects[k].tick) / blendTicks)
                let s = u * u * (3 - 2 * u)
                current += (try distance(subjects[k], t) - current) * s
            }
            return Array(repeating: current, count: context.channels)
        }
    }
}
