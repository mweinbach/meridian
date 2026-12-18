import Foundation

/// The surface cut open so that the cross field becomes one pair of
/// coordinate directions, with every condition a quad grid puts on those
/// coordinates written in whole numbers: how the two sides of a cut relate,
/// where singular vertices may lie, and which lines feature edges run on.
struct QuadChart {
    let mesh: QuadSurface
    let frames: QuadFrames
    /// Angle of the u direction in each triangle. v is a quarter turn on.
    var heading: [Double]
    /// The field's direction of each feature line, per half-edge.
    let lineAngle: [Double]
    /// Quarter turns of the coordinates across each half-edge; zero except on cuts.
    var turn: [Int8]
    var isCut: [Bool]
    var isSingular: [Bool]
    /// How much wider the grid opens around each vertex than the surface does:
    /// five quarters where five quads meet on flat ground, one at ordinary vertices.
    var opening: [Double]
    /// Each corner's coordinates are its vertex's own pair, turned and shifted.
    var cornerTurn: [Int8]
    var cornerShift: [QuadShift]
    /// Per vertex coordinate: a place among the real unknowns, or -1 where it is a whole number.
    var real: [Int32]
    var whole: [QuadForm]
    var realCount = 0
    var unknowns = 0
    var integers = QuadIntegers(count: 0)
    private var assigned: [Bool]

    init(_ mesh: QuadSurface, _ frames: QuadFrames, _ field: QuadField) throws {
        self.mesh = mesh
        self.frames = frames
        lineAngle = field.lineAngle
        let faces = mesh.triangleCount
        // Comb the crosses along a spanning tree of triangles; other edges are cut candidates.
        var comb = [Int](repeating: -1, count: faces), tree = [Bool](repeating: false, count: mesh.corner.count)
        var queue: [Int] = [], head = 0
        for seed in 0..<faces where comb[seed] < 0 {
            comb[seed] = 0
            queue.append(seed)
            while head < queue.count {
                let t = queue[head]
                head += 1
                for h in 3 * t..<3 * t + 3 where mesh.twin[h] >= 0 {
                    let g = Int(mesh.twin[h])
                    guard comb[g / 3] < 0 else { continue }
                    comb[g / 3] = (comb[t] + Int(field.turn[h])) % 4
                    tree[h] = true
                    tree[g] = true
                    queue.append(g / 3)
                }
            }
        }
        heading = (0..<faces).map { field.angle[$0] + Double(comb[$0]) * .pi / 2 }
        turn = [Int8](repeating: 0, count: mesh.corner.count)
        for h in mesh.corner.indices where mesh.twin[h] >= 0 {
            turn[h] = Int8((comb[h / 3] + Int(field.turn[h]) - comb[Int(mesh.twin[h]) / 3] + 8) % 4)
        }
        isCut = mesh.corner.indices.map { mesh.twin[$0] >= 0 && !tree[$0] }
        // A vertex is singular when its cross does not come back to itself, or comes back after too many turns.
        isSingular = (0..<mesh.vertexCount).map { v in
            guard mesh.outgoing[v] >= 0, !mesh.isBorder(v) else { return false }
            var sum = 0
            mesh.forEachOutgoing(v) { sum += Int(field.turn[QuadSurface.prev($0)]) }
            return sum % 4 != 0 || field.index[v] != 0
        }
        let singular = isSingular
        opening = (0..<mesh.vertexCount).map { v in
            guard singular[v] else { return 1 }
            var around = 0.0
            mesh.forEachOutgoing(v) { around += QuadField.cornerAngle(mesh, $0) }
            return max(0.5, min(2, Double(4 - Int(field.index[v])) * (.pi / 2) / max(around, 1e-9)))
        }
        cornerTurn = [Int8](repeating: 0, count: mesh.corner.count)
        cornerShift = [QuadShift](repeating: QuadShift(), count: mesh.corner.count)
        real = [Int32](repeating: -1, count: 2 * mesh.vertexCount)
        whole = [QuadForm](repeating: QuadForm(), count: 2 * mesh.vertexCount)
        assigned = [Bool](repeating: false, count: 2 * mesh.vertexCount)
        prune()
        let shifts = chains()
        var rows = place(shifts)
        rows += follow()
        integers = QuadIntegers(count: unknowns)
        for row in rows where !integers.require(row) {
            throw ModelingError("The feature lines of this surface leave no consistent quad layout")
        }
    }

    private func cutDegree(_ v: Int) -> Int {
        var count = 0
        mesh.forEachOutgoing(v) { if isCut[$0] { count += 1 } }
        return count
    }

    /// Drop cut edges that end at an ordinary vertex until only useful ones remain.
    private mutating func prune() {
        var degree = (0..<mesh.vertexCount).map { cutDegree($0) }
        func holds(_ v: Int) -> Bool { isSingular[v] || mesh.isBorder(v) }
        var stack = (0..<mesh.vertexCount).filter { degree[$0] == 1 && !holds($0) }
        while let v = stack.popLast() {
            guard degree[v] == 1 else { continue }
            guard let h = mesh.outgoingList(v).first(where: { isCut[$0] }) else { continue }
            let w = mesh.target(h)
            isCut[h] = false
            isCut[Int(mesh.twin[h])] = false
            degree[v] -= 1
            degree[w] -= 1
            if degree[w] == 1 && !holds(w) { stack.append(w) }
        }
    }

    /// Give every cut line between two nodes one shift. Returns it per half-edge.
    private mutating func chains() -> [Int: QuadShift] {
        var shifts: [Int: QuadShift] = [:]
        func isNode(_ v: Int) -> Bool { isSingular[v] || mesh.isBorder(v) || cutDegree(v) != 2 }
        var fresh = unknowns
        func run(_ start: Int) {
            let shift = QuadShift(u: QuadForm(unknown: fresh), v: QuadForm(unknown: fresh + 1))
            let back = QuadShift() - shift.turned(-Int(turn[start]))
            fresh += 2
            var h = start
            while true {
                shifts[h] = shift
                shifts[Int(mesh.twin[h])] = back
                let v = mesh.target(h)
                if isNode(v) { break }
                guard let onward = mesh.outgoingList(v).first(where: { isCut[$0] && $0 != Int(mesh.twin[h]) }), shifts[onward] == nil else { break }
                h = onward
            }
        }
        for v in 0..<mesh.vertexCount where mesh.outgoing[v] >= 0 && isNode(v) {
            for h in mesh.outgoingList(v) where isCut[h] && shifts[h] == nil { run(h) }
        }
        // Loops that meet no node.
        for h in mesh.corner.indices where isCut[h] && shifts[h] == nil { run(h) }
        unknowns = fresh
        return shifts
    }

    /// Relate the corners around each vertex, and state what closing the circle demands.
    private mutating func place(_ shifts: [Int: QuadShift]) -> [QuadForm] {
        var rows: [QuadForm] = []
        for v in 0..<mesh.vertexCount where mesh.outgoing[v] >= 0 {
            var quarters = 0, shift = QuadShift()
            let fan = mesh.outgoingList(v)
            for (i, h) in fan.enumerated() {
                cornerTurn[h] = Int8(quarters)
                cornerShift[h] = shift
                let p = QuadSurface.prev(h)
                if isCut[p], i + 1 < fan.count || !mesh.isBorder(v) {
                    quarters = (quarters + Int(turn[p])) % 4
                    shift = shift.turned(Int(turn[p])) + shifts[p]!
                }
            }
            guard !mesh.isBorder(v) else { continue }
            if isSingular[v] {
                let own = QuadShift(u: QuadForm(unknown: unknowns), v: QuadForm(unknown: unknowns + 1))
                unknowns += 2
                assign(2 * v, own.u)
                assign(2 * v + 1, own.v)
                let gap = own.turned(quarters) + shift - own
                rows += [gap.u, gap.v].filter { !$0.isZero }
            } else { rows += [shift.u, shift.v].filter { !$0.isZero } }
        }
        return rows
    }

    private mutating func assign(_ slot: Int, _ form: QuadForm) {
        whole[slot] = form
        assigned[slot] = true
    }

    /// Coordinate `c` of a corner: plus or minus one coordinate of its vertex, plus a shift.
    func component(_ h: Int, _ c: Int) -> (slot: Int, sign: Int, shift: QuadForm) {
        let v = 2 * Int(mesh.corner[h]), shift = cornerShift[h][c]
        switch (Int(cornerTurn[h]), c) {
        case (0, 0): return (v, 1, shift)
        case (0, _): return (v + 1, 1, shift)
        case (1, 0): return (v + 1, -1, shift)
        case (1, _): return (v, 1, shift)
        case (2, 0): return (v, -1, shift)
        case (2, _): return (v + 1, -1, shift)
        case (_, 0): return (v + 1, 1, shift)
        default: return (v, -1, shift)
        }
    }

    /// The coordinate that stays constant along a feature edge.
    func constantCoordinate(_ h: Int) -> Int {
        let quarters = Int(((lineAngle[h] - heading[h / 3]) / (.pi / 2)).rounded())
        return quarters % 2 == 0 ? 1 : 0
    }

    /// Hold one coordinate of every feature line at a whole number.
    private mutating func follow() -> [QuadForm] {
        var rows: [QuadForm] = [], done = [Bool](repeating: false, count: mesh.corner.count)
        for seed in mesh.corner.indices where mesh.feature[seed] && !done[seed] {
            var queue = [seed], head = 0
            while head < queue.count {
                let h = queue[head]
                head += 1
                guard !done[h] else { continue }
                done[h] = true
                if mesh.twin[h] >= 0 { done[Int(mesh.twin[h])] = true }
                let c = constantCoordinate(h), a = component(h, c), b = component(QuadSurface.next(h), c)
                // a.sign * A + a.shift == b.sign * B + b.shift
                switch (assigned[a.slot], assigned[b.slot]) {
                case (false, false):
                    assign(a.slot, QuadForm(unknown: unknowns))
                    unknowns += 1
                    assign(b.slot, (whole[a.slot].scaled(a.sign) + a.shift - b.shift).scaled(b.sign))
                case (true, false): assign(b.slot, (whole[a.slot].scaled(a.sign) + a.shift - b.shift).scaled(b.sign))
                case (false, true): assign(a.slot, (whole[b.slot].scaled(b.sign) + b.shift - a.shift).scaled(a.sign))
                default:
                    let gap = whole[a.slot].scaled(a.sign) + a.shift - whole[b.slot].scaled(b.sign) - b.shift
                    if !gap.isZero { rows.append(gap) }
                }
                for v in [Int(mesh.corner[h]), mesh.target(h)] {
                    mesh.forEachOutgoing(v) { x in
                        if mesh.feature[x] && !done[x] { queue.append(x) }
                        let p = QuadSurface.prev(x)
                        if mesh.feature[p] && !done[p] { queue.append(p) }
                    }
                }
            }
        }
        for slot in real.indices where !assigned[slot] && mesh.outgoing[slot / 2] >= 0 {
            real[slot] = Int32(realCount)
            realCount += 1
        }
        return rows
    }
}
