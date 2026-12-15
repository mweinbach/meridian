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

    /// How far a point on a branch has come from the parent's coordinates to
    /// the branch's own: 0 where the branch meets its parent or a sibling,
    /// 1 from `reach` metres out, and sooner toward the crotch. `turn` is
    /// the point's turn round the branch.
    func weight(_ p: V3, of b: Int, turn: Float) -> Float {
        let inside = 0.5 + 0.5 * cosf(2 * .pi * turn)
        let reach = reach[b] * (1 - (1 - GrowthBarkLayout.crotch) * inside * inside)
        let parent = branches[b].parent, own = distance(p, to: b)
        var margin = reach
        func consider(_ other: Int, _ gain: Float) {
            guard gain * (outside(p, other) - own) < margin else { return }
            margin = min(margin, gain * (distance(p, to: other) - own))
        }
        consider(parent, 1)
        for other in children[parent] where other != b { consider(other, GrowthBarkLayout.siblings) }
        let x = max(0, min(1, margin / reach))
        return x * x * (3 - 2 * x)
    }

    /// Bark coordinates of a triangle's corners on one branch, eased into
    /// its parent's near its base. `child` is the branch the coordinates are
    /// wanted for when this one is its parent, or -1 for the branch's own
    /// triangles: turns are then counted from where the child leaves, so
    /// they do not jump under it.
    func mapped(_ p: [V3], on b: Int, via child: Int) -> [V2] {
        let c = corners(p, on: b, via: child, meets: [false, false, false])
        guard let under = c.under else { return c.own }
        return (0..<3).map { under[$0] + (c.own[$0] - under[$0]) * c.weight[$0] }
    }

    /// The branch's own coordinates at a triangle's corners, and, where any
    /// corner is near enough the fork to ease, the parent's coordinates there
    /// and how far each corner has come from them to its own. A corner that
    /// `meets` the parent's or a sibling's wood, a vertex their triangles
    /// share, takes the parent's coordinates alone, as theirs do there.
    func corners(_ p: [V3], on b: Int, via child: Int, meets: [Bool]) -> (own: [V2], under: [V2]?, weight: [Float]) {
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
        let w = (0..<3).map { meets[$0] ? 0 : weight(p[$0], of: b, turn: spots[$0].turn) }
        guard w.contains(where: { $0 < 1 }) else { return (own, nil, whole) }
        return (own, mapped(p, on: parent, via: b), w)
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
