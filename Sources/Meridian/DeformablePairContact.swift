import Foundation

enum DeformablePairContact {
    struct Bounds {
        let low, high: D3

        func overlaps(_ other: Bounds, margin: Double) -> Bool {
            high.x + margin >= other.low.x && other.high.x + margin >= low.x
                && high.y + margin >= other.low.y && other.high.y + margin >= low.y
                && high.z + margin >= other.low.z && other.high.z + margin >= low.z
        }
    }

    static func bounds(of points: [D3], pad: Double = 0) -> Bounds {
        guard let first = points.first else { return Bounds(low: .zero, high: .zero) }
        var low = first, high = first
        for p in points {
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
        }
        let extent = D3(repeating: pad)
        return Bounds(low: low - extent, high: high + extent)
    }

    /// Groups arrive in entity order. Include the entire predicted path,
    /// even if the two end boxes no longer overlap.
    static func resolve(_ solvers: inout [DeformableSolver]) {
        guard solvers.count > 1 else { return }
        let boxes = solvers.map { solver in
            let start = bounds(of: solver.prior)
            let end = bounds(of: solver.x)
            let pad = D3(repeating: solver.settings.resolvedThickness)
            return Bounds(low: pointwiseMin(start.low, end.low) - pad,
                          high: pointwiseMax(start.high, end.high) + pad)
        }
        for a in 0..<(solvers.count - 1) {
            for b in (a + 1)..<solvers.count where boxes[a].overlaps(boxes[b], margin: 0) {
                let gap = solvers[a].settings.resolvedThickness + solvers[b].settings.resolvedThickness
                let friction = (solvers[a].settings.resolvedFriction * solvers[b].settings.resolvedFriction).squareRoot()
                var batch = DeformableContactBatch(gap: gap, friction: friction)
                var index = DeformableContactIndex()
                swap(&index, &solvers[a].contactIndex)
                batch.find(solvers[a], solvers[b], same: false, index: &index)
                swap(&index, &solvers[a].contactIndex)
                solvers[a].contactWork.add(batch.work)
                solvers[b].contactWork.add(batch.work)
                for hit in batch.hits {
                    let i = hit.reverse ? b : a, j = hit.reverse ? a : b
                    let impulse = batch.impulse(hit, solvers[i], solvers[j])
                    let wi = solvers[i].weight, wj = solvers[j].weight
                    hit.first.move(&solvers[i].x, wi, by: impulse)
                    hit.second.move(&solvers[j].x, wj, by: -impulse)
                }
            }
        }
    }
}

/// Freeze witness coordinates at impact, then project them against the
/// latest positions in primitive order. A vertex is a one-point patch and a
/// link a two-point patch. Zero weights keep pins and carried ends fixed.
struct DeformableContactBatch {
    struct Patch {
        let a, b, c: Int
        let bary: D3

        func point(_ x: [D3]) -> D3 { x[a] * bary.x + x[b] * bary.y + x[c] * bary.z }

        func inverse(_ w: [Double]) -> Double {
            let m = D3(w[a], w[b], w[c])
            return (bary * bary * m).sum()
        }

        func move(_ x: inout [D3], _ w: [Double], by impulse: D3) {
            x[a] += impulse * (w[a] * bary.x)
            if bary.y > 0 { x[b] += impulse * (w[b] * bary.y) }
            if bary.z > 0 { x[c] += impulse * (w[c] * bary.z) }
        }
    }

    struct Hit {
        let first, second: Patch
        let normal: D3
        let reverse: Bool
    }

    let gap, friction: Double
    var work = DeformableContactWork()
    var hits = [Hit]()

    func impulse(_ hit: Hit, _ a: DeformableSolver, _ b: DeformableSolver) -> D3 {
        let p = hit.first, q = hit.second, n = hit.normal
        let relative = p.point(a.x) - q.point(b.x)
        let depth = gap - (relative * n).sum()
        let inverse = p.inverse(a.weight) + q.inverse(b.weight)
        guard depth > 0, inverse > 1e-18 else { return .zero }
        var push = n * depth
        if friction > 0 {
            let travel = relative - (p.point(a.prior) - q.point(b.prior))
            let slide = travel - n * (travel * n).sum()
            let slip = slide.norm
            if slip > 1e-12 { push -= slide * min(1, friction * depth / slip) }
        }
        return push / inverse
    }

    mutating func find(_ a: DeformableSolver, _ b: DeformableSolver, same: Bool,
                       index: inout DeformableContactIndex) {
        index.begin(particles: same ? a.x.count : a.x.count + b.x.count)
        if !b.triangles.isEmpty {
            vertices(a, against: b, same: same, reverse: false, index: &index)
        }
        if !same && !a.triangles.isEmpty && !index.exhausted {
            vertices(b, against: a, same: false, reverse: true, index: &index)
        }
        if !index.exhausted && !a.stretch.isEmpty && !b.stretch.isEmpty {
            edges(a, b, same: same, index: &index)
        }
        if index.exhausted { work.exhaustedSearches += 1 }
    }

    private mutating func vertices(_ points: DeformableSolver, against mesh: DeformableSolver,
                                   same: Bool, reverse: Bool, index: inout DeformableContactIndex) {
        index.build(points, edges: false)
        let pad = D3(repeating: gap)
        let t = mesh.triangles
        for k in stride(from: 0, to: t.count, by: 3) {
            let a = Int(t[k]), b = Int(t[k + 1]), c = Int(t[k + 2])
            let old = mesh.prior, end = mesh.x
            let lo = pointwiseMin(pointwiseMin(old[a], old[b]), old[c])
            let hi = pointwiseMax(pointwiseMax(old[a], old[b]), old[c])
            let low = pointwiseMin(lo, pointwiseMin(pointwiseMin(end[a], end[b]), end[c])) - pad
            let high = pointwiseMax(hi, pointwiseMax(pointwiseMax(end[a], end[b]), end[c])) + pad
            for i in index.query(low, high, work: &work) {
                if same && (i == a || i == b || i == c) { continue }
                test(points, mesh, i, i, a, b, c, reverse: reverse)
            }
            if index.exhausted { return }
        }
    }

    private mutating func edges(_ a: DeformableSolver, _ b: DeformableSolver,
                                same: Bool, index: inout DeformableContactIndex) {
        index.build(b, edges: true)
        let pad = D3(repeating: gap)
        for i in a.stretch.indices {
            if !a.brokenStretch.isEmpty && a.brokenStretch[i] { continue }
            let p = Int(a.stretch[i].a), q = Int(a.stretch[i].b)
            let low = pointwiseMin(pointwiseMin(a.prior[p], a.prior[q]), pointwiseMin(a.x[p], a.x[q])) - pad
            let high = pointwiseMax(pointwiseMax(a.prior[p], a.prior[q]), pointwiseMax(a.x[p], a.x[q])) + pad
            for j in index.query(low, high, work: &work) {
                if same && j <= i { continue }
                if !b.brokenStretch.isEmpty && b.brokenStretch[j] { continue }
                let r = Int(b.stretch[j].a), s = Int(b.stretch[j].b)
                if same {
                    if p == r || p == s || q == r || q == s { continue }
                    if a.rig.kind == .rope && j == i + 2 &&
                        (a.brokenStretch.isEmpty || !a.brokenStretch[i + 1]) { continue }
                }
                test(a, b, p, q, r, s, s, reverse: false)
            }
            if index.exhausted { return }
        }
    }
}
