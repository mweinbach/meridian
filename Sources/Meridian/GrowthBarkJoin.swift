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

    /// Where the two nearest branches a point could ease out of are within
    /// this share of the reach of each other, the point eases toward its own
    /// coordinates, and where they are equally near it shows its own alone:
    /// where one gives way to the other, neither's coordinates show, so the
    /// bark does not slip where three or more branches meet.
    static let tie: Float = 0.5

    /// Weight over which the carried parent coordinates ease from the corner
    /// itself to the ray-sighted point on the parent, so they do not step
    /// across the jagged trunk-branch seam.
    static let sight: Float = 0.35

    /// How far a point on a branch has come from the coordinates it eases
    /// out of to its own: 0 where the branch meets its parent, a sibling or
    /// a branch it touches, 1 from `reach` metres out, and sooner toward
    /// the crotch and where two of those are about as near. `turn` is the
    /// point's turn round the branch. `from` is whose coordinates it eases
    /// out of there: the parent's, which a sibling's meet too, or those of
    /// the branch it touches.
    func weight(_ p: V3, of b: Int, turn: Float) -> (weight: Float, from: Int) {
        let parent = branches[b].parent, own = distance(p, to: b)
        let inside = 0.5 + 0.5 * cosf(2 * .pi * turn)
        let reach = parent >= 0 ? reach[b] * (1 - (1 - GrowthBarkLayout.crotch) * inside * inside) : reach[b]
        let span = reach * GrowthBarkLayout.tie
        // The nearest of them, and the nearest other, as far out as either matters.
        var first = (margin: reach + span, from: parent), second = reach + span
        func consider(_ other: Int, _ gain: Float, as source: Int) {
            guard gain * (outside(p, other) - own) < (source == first.from ? first.margin : second) else { return }
            let m = gain * (distance(p, to: other) - own)
            if source == first.from {
                first.margin = min(first.margin, m)
            } else if m < first.margin {
                (second, first) = (first.margin, (m, source))
            } else {
                second = min(second, m)
            }
        }
        if parent >= 0 {
            consider(parent, 1, as: parent)
            for other in children[parent] where other != b { consider(other, GrowthBarkLayout.siblings, as: parent) }
        }
        for other in touches[b] { consider(other, GrowthBarkLayout.siblings, as: other) }
        let x = max(0, min(1, first.margin / reach)), apart = max(0, min(1, (second - first.margin) / span))
        // Near the foot of a branch that eases out of this one, this one keeps
        // its own coordinates, which are what that branch starts from there.
        var lift: Float = 1
        for other in followers[b] where self.reach[other] > 0 {
            let span = self.reach[other]
            if multiRoot && parent == 0 {
                let box = outside(p, other)
                guard box == 0 || box - own < span else { continue }
                let margin = max(0, distance(p, to: other) - own)
                let limit = min(span, max(0, first.margin) + margin)
                let y = limit > 0 ? max(0, min(1, margin / limit)) : 0
                lift = min(lift, y * y * (3 - 2 * y))
            } else if outside(p, other) < 2 * span {
                let y = max(0, min(1, (distance(p, to: other) - span) / span))
                lift = min(lift, y * y * (3 - 2 * y))
            }
        }
        return (1 - (1 - x * x * (3 - 2 * x)) * apart * apart * (3 - 2 * apart) * lift, first.from)
    }

    /// The branches each branch eases out of where it touches them, besides
    /// its parent and siblings: those that come before it, as thicker
    /// branches do, and pass within its reach. A branch never eases out of
    /// one that comes after it, so no two ease out of each other.
    static func touching(_ branches: [GrowthBranch], reach: [Float], floor: Float, boxes: [(low: V3, high: V3)]) -> [[Int]] {
        branches.indices.map { b in
            let parent = branches[b].parent
            guard reach[b] > 0 else { return [] }
            let gap = reach[b]
            return (0..<b).filter { x in
                guard x != parent, parent < 0 || branches[x].parent != parent else { return false }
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

    /// What `meets` gives for a corner that keeps its branch's own coordinates.
    static let keeps = -2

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

    /// How far each corner of a triangle on branch `b` has eased to the
    /// branch's own coordinates, and out of whose. `meets` gives, for a
    /// corner and a branch, when the corner is on a vertex that the branch
    /// shares with another's triangles, whose coordinates the branch takes
    /// alone there, as that other's triangles show them; `keeps` where it
    /// keeps its own there; -1 for the rest.
    func eases(_ p: [V3], on b: Int, meets: (Int, Int) -> Int) -> [(weight: Float, from: Int)]? {
        guard reach[b] > 0 else { return nil }
        return (0..<3).map { i in
            let met = meets(i, b)
            if met == GrowthBarkLayout.keeps { return (1, -1) }
            return met >= 0 ? (0, met) : weight(p[i], of: b, turn: place(p[i], on: b).turn)
        }
    }

    /// The branch's own coordinates at a triangle's corners, and, where any
    /// corner is near enough a fork or a branch it touches to ease, the
    /// coordinates it eases out of there, how far each corner has come
    /// from them to its own, and whose they are. `meets` is as `eases`
    /// takes it; `eased`, when given, is what `eases` gave.
    func corners(_ p: [V3], on b: Int, via child: Int, meets: (Int, Int) -> Int,
                 eased given: [(weight: Float, from: Int)]? = nil,
                 fullSight: Bool = false) -> (own: [V2], under: [V2]?, weight: [Float], from: Int) {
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
        guard let eased = given ?? eases(p, on: b, meets: meets) else { return (own, nil, whole, -1) }
        let w = eased.map(\.weight)
        guard w.contains(where: { $0 < 1 }) else { return (own, nil, whole, -1) }
        // The whole triangle eases out of one branch's coordinates: the one its most eased corner does.
        let from = eased.min { $0.weight < $1.weight }!.from
        var under: [V2]
        if parent >= 0 && from == parent {
            // The parent's coordinates at a corner are those where a ray from the
            // branch's base through the corner leaves the parent, eased in from
            // the corner itself as the weight leaves 0 so the projection is smooth
            // across the parent- or sibling-shared seam edges.
            // Sighted projection is tapered toward the crotch (`inside * inside`),
            // where radial projection folds back toward the parent's axis; the
            // outside of the fork keeps its undistorted radial coordinates unless
            // a stalled unfold asks for full sighting on this branch.
            let shared = (0..<3).map { meets($0, b) == parent }
            let seen = (0..<3).map { i -> V3 in
                guard !shared[i], w[i] > 0 else { return p[i] }
                let t = min(1, w[i] / GrowthBarkLayout.sight)
                var s = t * t * (3 - 2 * t)
                if !fullSight {
                    let inside = 0.5 + 0.5 * cosf(2 * .pi * spots[i].turn)
                    s *= inside * inside
                }
                guard s > 0 else { return p[i] }
                return p[i] + (sighted(p[i], from: b) - p[i]) * s
            }
            under = mapped(seen, on: parent, via: b) { i, branch in shared[i] ? meets(i, branch) : -1 }
        } else {
            under = mapped(p, on: from, via: -1, meets: meets)
        }
        // A corner on a vertex shared with another branch than the one the
        // triangle eases out of, where three meet, takes that one's coordinates,
        // as its triangles show them, whole repeats nearest the triangle's.
        for i in 0..<3 {
            let met = meets(i, b)
            guard met >= 0, met != from else { continue }
            let theirs = mapped([p[i], p[i], p[i]], on: met, via: met == parent ? b : -1) { _, branch in meets(i, branch) }[0]
            under[i] = theirs - (theirs - under[i]).rounded(.toNearestOrAwayFromZero)
        }
        return (own, under, w, from)
    }

    /// Where the ray from the base of branch `b`, on its parent's axis,
    /// through a point of its wood leaves the parent's wood. Seen from the
    /// base, the branch's wood does not fold over itself: each point lies on
    /// a ray of its own, which leaves the parent once, inside the branch's
    /// foot. So the parent's coordinates carried on this way run inward from
    /// the foot all round, where carried straight across from the parent's
    /// axis they turn back on themselves in the crotch.
    func sighted(_ p: V3, from b: Int) -> V3 {
        let parent = branches[b].parent, q = eye[b]
        guard distance(p, to: parent) > 0, distance(q, to: parent) < 0 else { return p }
        var low: Float = 0, high: Float = 1
        for _ in 0..<20 {
            let mid = (low + high) * 0.5
            if distance(q + (p - q) * mid, to: parent) < 0 { low = mid } else { high = mid }
        }
        return q + (p - q) * high
    }

    /// A difference of turns taken the short way round, -0.5...0.5.
    private static func half(_ turn: Float) -> Float { turn - turn.rounded() }

    /// Set a branch's bark to meet its parent's: find where its axis leaves
    /// the parent's wood, turn its wrap to face the crotch there, and slide
    /// its coordinates to match the parent's on the side away from it.
    mutating func join(_ b: Int, blend: Float) {
        let branch = branches[b], parent = branch.parent
        var segment = branch.points.count - 1, t: Float = 1, before = distance(branch.points[0], to: parent)
        if multiRoot && parent == 0 && before >= 0 {
            (segment, t) = (1, 0)
        } else {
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
        // A branch's radius back from where it leaves, toward where it starts on the parent's axis.
        let back = branch.points[0] - leaves
        eye[b] = leaves + back * min(1, radius / max(length(back), 1e-6))
        if multiRoot && parent == 0 && distance(eye[b], to: parent) >= 0 {
            // A base-overlapping child can start just outside the virtual trunk; step back
            // along its own axis so the sighting eye sits behind its foot inside the base.
            let baseR = max(trunk.radii[0], floor), depth = min(radius * 0.25, baseR * 0.25)
            var best = leaves - axis * radius, bestD = distance(best, to: parent)
            for mult in [Float(1.5), 2, 2.5] where bestD >= -depth {
                let cand = leaves - axis * (radius * mult), d = distance(cand, to: parent)
                if d < bestD { (best, bestD) = (cand, d) }
            }
            if bestD >= -depth {
                let ta = trunk.points[0], te = trunk.points[1] - ta
                let u = dot(te, te) > 0 ? max(0, min(1, dot(best - ta, te) / dot(te, te))) : 0
                let center = ta + te * u, offset = best - center, span = length(offset)
                let target = max(0, baseR - min(radius * 0.5, baseR * 0.5))
                best = span > 1e-6 ? center + offset * min(1, target / span) : center
            }
            eye[b] = best
        }
    }
}
