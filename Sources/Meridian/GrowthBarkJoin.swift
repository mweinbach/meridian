import Foundation

/// How a branch's bark meets its parent's. A branch's own coordinates wind
/// round it and the parent's do not, so the two cannot agree all the way
/// round a fork. Instead the branch starts with the parent's coordinates
/// where it leaves the parent, and eases into its own over a few radii. Its
/// own are slid so they match the parent's on the outside of the fork, and
/// wrap on the inside, in the crotch, which is where the one short break
/// that remains is hidden.
extension GrowthBarkLayout {
    /// Sibling branches ease twice as fast as a branch does from its parent,
    /// so two that only pass close to each other far out are hardly changed.
    static let siblings: Float = 2

    /// Signed distance from a point to a whole branch's wood.
    func distance(_ p: V3, to b: Int) -> Float {
        var best = Float.infinity
        for s in 1..<branches[b].points.count { best = min(best, capsule(p, b, s).distance) }
        return best
    }

    /// No nearer than this is the point to the branch: its distance to the box round it.
    private func outside(_ p: V3, _ b: Int) -> Float {
        length(pointwiseMax(pointwiseMax(boxes[b].low - p, p - boxes[b].high), V3(repeating: 0)))
    }

    /// The easing is this much shorter in the crotch than on the outside of
    /// the fork, which shortens the break left where the coordinates wrap.
    static let crotch: Float = 0.3

    /// How far a point on a branch has come from the coordinates it eases
    /// out of to its own: 0 where the branch meets its parent, a sibling or
    /// a branch it touches, 1 from `reach` metres out, and sooner toward
    /// the crotch. `turn` is the point's turn round the branch. `from` is
    /// whose coordinates it eases out of there: the parent's, which a
    /// sibling's meet too, or those of the branch it touches.
    func weight(_ p: V3, of b: Int, turn: Float) -> (weight: Float, from: Int) {
        let inside = 0.5 + 0.5 * cosf(2 * .pi * turn)
        let reach = reach[b] * (1 - (1 - GrowthBarkLayout.crotch) * inside * inside)
        let parent = branches[b].parent, own = distance(p, to: b)
        var margin = reach, from = parent
        func consider(_ other: Int, _ gain: Float, as source: Int) {
            guard gain * (outside(p, other) - own) < margin else { return }
            let m = gain * (distance(p, to: other) - own)
            if m < margin { (margin, from) = (m, source) }
        }
        consider(parent, 1, as: parent)
        for other in children[parent] where other != b { consider(other, GrowthBarkLayout.siblings, as: parent) }
        for other in touches[b] { consider(other, GrowthBarkLayout.siblings, as: other) }
        let x = max(0, min(1, margin / reach))
        // Near the foot of a branch that eases out of this one, this one keeps
        // its own coordinates, which are what that branch starts from there.
        var lift: Float = 1
        for other in followers[b] where self.reach[other] > 0 && outside(p, other) < 2 * self.reach[other] {
            let span = self.reach[other], y = max(0, min(1, (distance(p, to: other) - span) / span))
            lift = min(lift, y * y * (3 - 2 * y))
        }
        return (1 - (1 - x * x * (3 - 2 * x)) * lift, from)
    }

    /// The branches each branch eases out of where it touches them, besides
    /// its parent and siblings: those that come before it, as thicker
    /// branches do, and pass within its reach. A branch never eases out of
    /// one that comes after it, so no two ease out of each other.
    static func touching(_ branches: [GrowthBranch], reach: [Float], floor: Float, boxes: [(low: V3, high: V3)]) -> [[Int]] {
        branches.indices.map { b in
            let parent = branches[b].parent
            guard parent >= 0, reach[b] > 0 else { return [] }
            let gap = reach[b]
            return (0..<b).filter { x in
                guard x != parent, branches[x].parent != parent || branches[x].parent < 0 else { return false }
                let near = pointwiseMax(pointwiseMax(boxes[x].low - boxes[b].high, boxes[b].low - boxes[x].high), V3(repeating: 0))
                guard length(near) < gap else { return false }
                let one = branches[b], two = branches[x]
                for s in 1..<one.points.count {
                    for t in 1..<two.points.count {
                        let d = segments(one.points[s - 1], one.points[s], two.points[t - 1], two.points[t])
                        let r = max(one.radii[s - 1], one.radii[s], floor) + max(two.radii[t - 1], two.radii[t], floor)
                        if d - r < gap { return true }
                    }
                }
                return false
            }
        }
    }

    /// The least distance between two segments.
    private static func segments(_ a: V3, _ b: V3, _ c: V3, _ d: V3) -> Float {
        let u = b - a, v = d - c, w = a - c
        let uu = dot(u, u), uv = dot(u, v), vv = dot(v, v), uw = dot(u, w), vw = dot(v, w)
        let det = uu * vv - uv * uv
        var s: Float = det > 1e-12 ? max(0, min(1, (uv * vw - vv * uw) / det)) : 0
        var t: Float = vv > 0 ? max(0, min(1, (uv * s + vw) / vv)) : 0
        s = uu > 0 ? max(0, min(1, (uv * t - uw) / uu)) : 0
        t = vv > 0 ? max(0, min(1, (uv * s + vw) / vv)) : 0
        return length(a + u * s - (c + v * t))
    }

    /// Bark coordinates of a triangle's corners on one branch, eased into
    /// its parent's near its base. `child` is the branch the coordinates are
    /// wanted for when this one is its parent, or -1 for the branch's own
    /// triangles: turns are then counted from where the child leaves, so
    /// they do not jump under it.
    func mapped(_ p: [V3], on b: Int, via child: Int, meets: (Int, Int) -> Int = { _, _ in -1 }) -> [V2] {
        let c = corners(p, on: b, via: child, meets: meets)
        guard let under = c.under else { return c.own }
        return (0..<3).map { under[$0] + (c.own[$0] - under[$0]) * c.weight[$0] }
    }

    /// The branch's own coordinates at a triangle's corners, and, where any
    /// corner is near enough a fork or a branch it touches to ease, the
    /// coordinates it eases out of there and how far each corner has come
    /// from them to its own. `meets` gives, for a corner and a branch, when
    /// the corner is on a vertex that the branch shares with another's
    /// triangles, whose coordinates the branch takes alone there, as that
    /// other's triangles show them; -1 for the rest.
    func corners(_ p: [V3], on b: Int, via child: Int, meets: (Int, Int) -> Int) -> (own: [V2], under: [V2]?, weight: [Float]) {
        let spots = p.map { place($0, on: b) }
        var turns = spots.map(\.turn)
        if child >= 0 { turns = turns.map { anchor[child] + GrowthBarkLayout.half($0 - anchor[child]) } }
        if turns.max()! - turns.min()! > 0.5 {
            // The triangle lies across the wrap: count its corners from the furthest round.
            let last = turns.max()!
            turns = turns.map { last + GrowthBarkLayout.half($0 - last) }
            if child < 0 { turns = turns.map { $0 < 0.5 ? $0 + 1 : $0 } }
        }
        let k = around[b] * sense[b], along = sense[b] / tile.y
        let own = (0..<3).map { V2(turns[$0] * k, spots[$0].along * along) + shift[b] }
        let parent = branches[b].parent, whole = [Float](repeating: 1, count: 3)
        guard parent >= 0, reach[b] > 0 else { return (own, nil, whole) }
        let eased = (0..<3).map { i in
            let met = meets(i, b)
            return met >= 0 ? (weight: Float(0), from: met) : weight(p[i], of: b, turn: spots[i].turn)
        }
        let w = eased.map(\.weight)
        guard w.contains(where: { $0 < 1 }) else { return (own, nil, whole) }
        // The whole triangle eases out of one branch's coordinates: the one its most eased corner does.
        let from = eased.min { $0.weight < $1.weight }!.from
        return (own, mapped(p, on: from, via: from == parent ? b : -1, meets: meets), w)
    }

    /// A difference of turns taken the short way round, -0.5...0.5.
    private static func half(_ turn: Float) -> Float { turn - turn.rounded() }

    /// Set a branch's bark to meet its parent's: find where its axis leaves
    /// the parent's wood, turn its wrap to face the crotch there, and slide
    /// its coordinates to match the parent's on the side away from it.
    mutating func join(_ b: Int, blend: Float) {
        let branch = branches[b], parent = branch.parent
        var segment = branch.points.count - 1, t: Float = 1, before = distance(branch.points[0], to: parent)
        search: for s in 1..<branch.points.count {
            for step in 1...4 {
                let f = Float(step) / 4, d = distance(branch.points[s - 1] + (branch.points[s] - branch.points[s - 1]) * f, to: parent)
                if d >= 0 {
                    (segment, t) = (s, f - (d > before ? d / (d - before) : 0) / 4)
                    break search
                }
                before = d
            }
        }
        let a = branch.points[segment - 1], e = branch.points[segment] - a, leaves = a + e * t
        let axis = length(e) > 0 ? normalized(e) : V3(0, 1, 0)
        var normal = branch.normals[segment - 1] * (1 - t) + branch.normals[segment] * t
        normal = normalized(normal - axis * dot(normal, axis))
        // The parent's direction where the branch leaves it, taken the way the branch goes.
        let trunk = branches[parent]
        var nearest = Float.infinity, grain = V3(0, 1, 0)
        for s in 1..<trunk.points.count {
            let c = capsule(leaves, parent, s)
            if c.axis < nearest, length(trunk.points[s] - trunk.points[s - 1]) > 0 {
                (nearest, grain) = (c.axis, normalized(trunk.points[s] - trunk.points[s - 1]))
            }
        }
        let forward = dot(grain, axis) >= 0
        var crotch = (forward ? grain : -grain) - axis * dot(forward ? grain : -grain, axis)
        crotch = length(crotch) > 1e-3 ? normalized(crotch) : -normal
        phase[b] = atan2f(dot(crotch, cross(axis, normal)), dot(crotch, normal)) / (2 * .pi) + 0.5
        sense[b] = sense[parent] * (forward ? 1 : -1)
        let radius = max(branch.radii[segment - 1] * (1 - t) + branch.radii[segment] * t, floor)
        let foot = leaves - crotch * radius
        let under = mapped([foot, foot, foot], on: parent, via: -1)[0]
        anchor[b] = place(foot, on: parent).turn
        // The branch's own coordinates at the foot, before any easing.
        shift[b] = under - mapped([foot, foot, foot], on: b, via: -1)[0]
        reach[b] = blend * max(branch.radii[0], floor)
    }
}
