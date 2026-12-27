import Foundation

/// Work during the last solved tick. A limit is counted only when a search
/// actually leaves candidates or a time interval untested.
public struct DeformableContactWork: Sendable, Equatable {
    public internal(set) var candidates = 0
    public internal(set) var sweeps = 0
    public internal(set) var hits = 0
    public internal(set) var exhaustedSearches = 0
    public internal(set) var exhaustedSweeps = 0
    /// Convex parts and mesh candidates share one per-slice allowance.
    /// The solver resets this before detecting rigid contacts.
    var remaining = 4096

    mutating func allow(_ requested: Int) -> Int {
        let count = min(remaining, requested)
        if requested > count { exhaustedSearches += 1 }
        remaining -= count
        return count
    }

    mutating func add(_ work: Self) {
        candidates += work.candidates
        sweeps += work.sweeps
        hits += work.hits
        exhaustedSearches += work.exhaustedSearches
        exhaustedSweeps += work.exhaustedSweeps
    }
}

extension Game {
    /// Transient contact diagnostics, reset on an edit or load.
    public func deformableContactWork(_ id: String) -> DeformableContactWork? {
        deformables.contactWork[id]
    }
}

/// Refit swept boxes, including all the way to the far end of a stretched
/// link. A tree leaf may offer extra items. Reject those before narrow phase
/// and restore primitive order independently of the refit history.
struct DeformableContactIndex {
    private var tree = BoundsTree(), other = BoundsTree()
    private var indexingEdges = false
    private var lows = [D3](), highs = [D3]()
    private var candidates = [Int]()
    private var left = 0

    mutating func build(_ solver: DeformableSolver, edges: Bool) {
        if indexingEdges != edges {
            swap(&tree, &other)
            indexingEdges = edges
        }
        let count = edges ? solver.stretch.count : solver.x.count
        lows.removeAll(keepingCapacity: true)
        highs.removeAll(keepingCapacity: true)
        lows.reserveCapacity(count)
        highs.reserveCapacity(count)
        for i in 0..<count {
            let a = edges ? Int(solver.stretch[i].a) : i
            var lo = pointwiseMin(solver.prior[a], solver.x[a])
            var hi = pointwiseMax(solver.prior[a], solver.x[a])
            if edges {
                let b = Int(solver.stretch[i].b)
                lo = pointwiseMin(lo, pointwiseMin(solver.prior[b], solver.x[b]))
                hi = pointwiseMax(hi, pointwiseMax(solver.prior[b], solver.x[b]))
            }
            lows.append(lo)
            highs.append(hi)
        }
        if tree.items.count == count { tree.refit(low: lows, high: highs) }
        else { tree = BoundsTree(low: lows, high: highs) }
    }

    mutating func begin(particles: Int) {
        left = min(1_000_000, max(4096, 192 * particles))
    }

    mutating func query(_ low: D3, _ high: D3, work: inout DeformableContactWork) -> [Int] {
        candidates.removeAll(keepingCapacity: true)
        guard left > 0 else { return [] }
        var visits = 0
        tree.overlapping(low, high) { i in
            visits += 1
            let l = lows[i], h = highs[i]
            if l.x <= high.x && l.y <= high.y && l.z <= high.z &&
                h.x >= low.x && h.y >= low.y && h.z >= low.z { candidates.append(i) }
        }
        work.candidates += visits
        candidates.sort()
        let remaining = max(0, min(left, 32_768 - work.hits))
        if candidates.count > remaining { candidates.removeLast(candidates.count - remaining) }
        left -= visits
        if work.hits + candidates.count >= 32_768 { left = 0 }
        return candidates
    }

    var exhausted: Bool { left <= 0 }
}

extension DeformableSolver {
    /// Vertex/face and disjoint edge/edge constraints share the same sweep
    /// as two separate sheets. Use the current split topology and link flags.
    mutating func separate() {
        let gap = min(settings.resolvedThickness, 0.4 * rig.spacing) * (rig.kind == .rope ? 2 : 1)
        var batch = DeformableContactBatch(gap: gap, friction: settings.resolvedFriction)
        // Keep the index as substep scratch, outside the immutable detection inputs.
        var index = DeformableContactIndex()
        swap(&index, &contactIndex)
        batch.find(self, self, same: true, index: &index)
        swap(&index, &contactIndex)
        contactWork.add(batch.work)
        for hit in batch.hits {
            let impulse = batch.impulse(hit, self, self)
            hit.first.move(&x, weight, by: impulse)
            hit.second.move(&x, weight, by: -impulse)
        }
    }

    /// Closest parameters on closed segments, including a segment reduced to a point.
    static func nearest(_ p1: D3, _ q1: D3, _ p2: D3, _ q2: D3) -> (Double, Double) {
        let d1 = q1 - p1, d2 = q2 - p2, r = p1 - p2
        let a = (d1 * d1).sum(), e = (d2 * d2).sum(), f = (d2 * r).sum()
        guard e > 1e-18 else { return (a > 1e-18 ? min(1, max(0, -(d1 * r).sum() / a)) : 0, 0) }
        guard a > 1e-18 else { return (0, min(1, max(0, f / e))) }
        let b = (d1 * d2).sum(), c = (d1 * r).sum(), denom = a * e - b * b
        var s = denom > 1e-14 * a * e ? min(1, max(0, (b * f - c * e) / denom)) : 0
        var t = (b * s + f) / e
        if t < 0 { t = 0; s = min(1, max(0, -c / a)) }
        else if t > 1 { t = 1; s = min(1, max(0, (b - c) / a)) }
        return (s, t)
    }
}
