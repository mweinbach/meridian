import Foundation

/// Places whose grid coordinates are whole numbers by construction (singular
/// vertices, feature lines) can be rounded onto each other when they lie less
/// than a quad apart, which would leave quads of no size. This finds every
/// such pair ahead of time and, after a rounding, says which further
/// conditions keep the collapsed ones apart.
struct QuadSeparation {
    /// Differences, over the free unknowns, of which at least one must not be zero.
    private(set) var groups: [[QuadForm]] = []
    private var tried: [Int] = []
    /// Conditions found so far, in the order they were found.
    private(set) var demands: [(form: QuadForm, value: Int)] = []

    /// How many working edges apart two singular vertices are still checked against each other.
    private static let rings = 3

    private struct Move {
        var quarters = 0
        var shift = QuadShift()
        func callAsFunction(_ p: QuadShift) -> QuadShift { p.turned(quarters) + shift }
    }

    init(_ solve: QuadSolve) {
        let chart = solve.chart, mesh = chart.mesh
        func isWhole(_ slot: Int) -> Bool { chart.real[slot] < 0 }
        func coordinate(_ h: Int, _ c: Int) -> QuadForm? {
            let x = chart.component(h, c)
            return isWhole(x.slot) ? chart.whole[x.slot].scaled(x.sign) + x.shift : nil
        }
        func add(_ forms: [QuadForm]) {
            let restated = forms.map { solve.restated($0) }
            // A difference that is a number already is either fine or beyond help.
            guard !restated.contains(where: { $0.terms.isEmpty }) else { return }
            groups.append(restated)
        }
        // Singular vertices and feature corners near each other.
        var stamp = [Int32](repeating: -1, count: mesh.vertexCount)
        for s in 0..<mesh.vertexCount where mesh.outgoing[s] >= 0 && isWhole(2 * s) && isWhole(2 * s + 1) {
            let first = Int(mesh.outgoing[s])
            let home = QuadShift(u: coordinate(first, 0)!, v: coordinate(first, 1)!)
            var front: [(corner: Int, move: Move)] = [(first, Move())]
            stamp[s] = Int32(s)
            for _ in 0..<Self.rings {
                var next: [(corner: Int, move: Move)] = []
                for (hx, move) in front {
                    let x = Int(mesh.corner[hx])
                    mesh.forEachOutgoing(x) { e in
                        // From the chart of the triangle of `e` to that of `hx`, both seen from x.
                        let q = Int(chart.cornerTurn[hx]) - Int(chart.cornerTurn[e])
                        let local = Move(quarters: q, shift: chart.cornerShift[hx] - chart.cornerShift[e].turned(q))
                        let here = Move(quarters: move.quarters + q, shift: local.shift.turned(move.quarters) + move.shift)
                        for hy in [QuadSurface.next(e), QuadSurface.prev(e)] {
                            let y = Int(mesh.corner[hy])
                            guard stamp[y] != Int32(s) else { continue }
                            stamp[y] = Int32(s)
                            next.append((hy, here))
                            guard y > s, let u = coordinate(hy, 0), let v = coordinate(hy, 1) else { continue }
                            let gap = here(QuadShift(u: u, v: v)) - home
                            add([gap.u, gap.v])
                        }
                    }
                }
                front = next
            }
        }
        // Triangles between two lines that share a coordinate.
        for t in 0..<mesh.triangleCount {
            for c in 0..<2 {
                guard let a = coordinate(3 * t, c), let b = coordinate(3 * t + 1, c), let d = coordinate(3 * t + 2, c) else { continue }
                let gaps = [b - a, d - b, a - d].map { solve.restated($0) }
                guard !gaps.contains(where: { $0.terms.isEmpty && $0.constant != 0 }) else { continue }
                let open = gaps.filter { !$0.terms.isEmpty }
                if !open.isEmpty { groups.append(open) }
            }
        }
        tried = [Int](repeating: 0, count: groups.count)
    }

    /// Add a condition for every group the whole values `values` collapse.
    /// Returns false when there was nothing left to add.
    mutating func tighten(_ values: [Int], relaxed: [Double]) -> Bool {
        var added = false
        for (i, group) in groups.enumerated() where tried[i] < group.count && !group.contains(where: { $0.value(values) != 0 }) {
            // The widest gap of the unrounded layout first, quantized for a stable strict weak ordering.
            let buckets = group.map { Int64(min(abs($0.value(relaxed)), 1e12) * 1e6 + 0.5) }
            let order = group.indices.sorted { a, b in
                buckets[a] != buckets[b] ? buckets[a] > buckets[b] : a < b
            }
            let form = group[order[tried[i]]]
            tried[i] += 1
            guard !demands.contains(where: { $0.form == form || $0.form == -form }) else {
                added = true
                continue
            }
            demands.append((form, form.value(relaxed) < -1e-6 ? -1 : 1))
            added = true
        }
        return added
    }
}

extension QuadSolve {
    /// Whole values at a scale that keep apart everything `separation` knows about.
    func rounded(scale: Double, keeping separation: inout QuadSeparation) throws -> [Int] {
        let relaxed = relaxed(scale: scale)
        var state = roundingState(scale: scale), applied = 0
        var values: [Int] = []
        for _ in 0...12 {
            while applied < separation.demands.count {
                state.apply(separation.demands[applied])
                applied += 1
            }
            values = try state.finish()
            guard separation.tighten(values, relaxed: relaxed) else { break }
        }
        return values
    }
}
