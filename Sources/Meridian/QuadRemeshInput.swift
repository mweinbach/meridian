import Foundation

/// The source of a quad retopology as plain triangles in the remesher's own
/// coordinates: centered, scaled to a unit size, cut at the mirror plane.
struct QuadRemeshInput {
    /// The quads of every shell, numbered together, still in the remesher's coordinates.
    struct Built {
        var position: [D3] = []
        var faces: [[Int]] = []
        /// Edges to mark sharp, as vertex pairs.
        var sharp: [(Int, Int)] = []
        /// Vertices of the open border that lies on the mirror plane.
        var onPlane: [Bool] = []
    }

    /// What to build, in the remesher's coordinates.
    struct Request {
        /// Wanted number of quads over both halves of a mirrored surface, or nil when `edge` decides.
        var quads: Int?
        /// Wanted quad edge when `quads` is nil.
        var edge: Double?
        var adaptive = 0.0
        var sharp = true
        var sharpAngle = 40 * Double.pi / 180
        var guides: [QuadGuide] = []
        var threads = 1
    }

    /// Counts gathered while building.
    struct Tally {
        var repairedFaces = 0, shells = 0, droppedShells = 0, filledHoles = 0
    }

    var position: [D3]
    var corner: [Int32]
    /// Per half-edge: a marked sharp edge or a part border of the source.
    var marked: [Bool]
    /// Per vertex, how many times coarser than elsewhere the quads are.
    var size: [Double]
    let center: D3
    let scale: Double
    let axis: Int?
    /// Points of the kept source, for measuring how far the result strays.
    var keptSamples: [D3] = []

    /// Triangles already centered and scaled to a unit size. Points that coincide are joined and the surface is
    /// cut at the mirror plane.
    init(position: [D3], corner: [Int32], marked: [Bool], size: [Double], center: D3, scale: Double, axis: Int?) {
        (self.position, self.corner, self.marked, self.size) = (position, corner, marked, size)
        (self.center, self.scale, self.axis) = (center, scale, axis)
        // Imports that mark every edge sharp say nothing about where the creases are.
        if 4 * marked.filter({ $0 }).count > marked.count { self.marked = [Bool](repeating: false, count: marked.count) }
        joinShortEdges()
        if let axis { clip(axis) }
    }

    /// Join the two ends of every edge shorter than a millionth of the surface's size and drop the triangles that
    /// close up. Booleans and imports leave such pairs of points, with slivers between them that have no direction.
    private mutating func joinShortEdges() {
        var stands = Array(0..<position.count), joined = false
        func root(_ v: Int) -> Int {
            var v = v
            while stands[v] != v { v = stands[v] }
            return v
        }
        for h in corner.indices {
            let a = root(Int(corner[h])), b = root(Int(corner[QuadSurface.next(h)]))
            guard a != b, QuadMath.length(position[a] - position[b]) < 1e-6 else { continue }
            stands[max(a, b)] = min(a, b)
            joined = true
        }
        guard joined else { return }
        var corners: [Int32] = [], marks: [Bool] = []
        for t in 0..<corner.count / 3 {
            let kept = (0..<3).map { Int32(root(Int(corner[3 * t + $0]))) }
            guard kept[0] != kept[1], kept[1] != kept[2], kept[2] != kept[0] else { continue }
            corners += kept
            marks += marked[3 * t..<3 * t + 3]
        }
        (corner, marked) = (corners, marks)
    }

    /// Keep what lies on the positive side of the plane, cutting the triangles that cross it.
    private mutating func clip(_ axis: Int) {
        for v in position.indices where abs(position[v][axis]) < 1e-9 { position[v][axis] = 0 }
        var cuts: [EdgeKey: Int32] = [:], corners: [Int32] = [], marks: [Bool] = []
        for t in 0..<corner.count / 3 {
            var ring: [(vertex: Int32, mark: Bool)] = []
            for i in 0..<3 {
                let h = 3 * t + i, a = Int(corner[h]), b = Int(corner[QuadSurface.next(h)])
                let da = position[a][axis], db = position[b][axis]
                if da >= 0 { ring.append((Int32(a), marked[h])) }
                guard da * db < 0 else { continue }
                var cut = cuts[EdgeKey(a, b)]
                if cut == nil {
                    // From the lower index to the higher, so both sides of the edge get the same point.
                    let (first, second) = a < b ? (a, b) : (b, a)
                    let s = position[first][axis] / (position[first][axis] - position[second][axis])
                    var p = position[first] + (position[second] - position[first]) * s
                    p[axis] = 0
                    cut = Int32(position.count)
                    position.append(p)
                    size.append(size[first] + (size[second] - size[first]) * s)
                    cuts[EdgeKey(a, b)] = cut
                }
                ring.append((cut!, da < 0 && marked[h]))
            }
            guard ring.count >= 3, ring.contains(where: { position[Int($0.vertex)][axis] > 0 }) else { continue }
            for j in 1..<(ring.count - 1) {
                corners += [ring[0].vertex, ring[j].vertex, ring[j + 1].vertex]
                marks += [j == 1 && ring[0].mark, ring[j].mark, j + 1 == ring.count - 1 && ring[j + 1].mark]
            }
        }
        (corner, marked) = (corners, marks)
    }

    /// Close border loops shorter than `limit` around with a fan about their middle.
    /// Loops on the mirror plane stay open: the other half closes them.
    private mutating func fillHoles(shorterThan limit: Double, area: Double) -> Int {
        let twin = QuadSurface.twins(corner, vertices: position.count)
        var leaving = [Int32](repeating: -1, count: position.count), tangled = [Bool](repeating: false, count: position.count)
        for h in corner.indices where twin[h] < 0 {
            let v = Int(corner[h])
            if leaving[v] >= 0 { tangled[v] = true }
            leaving[v] = Int32(h)
        }
        var seen = [Bool](repeating: false, count: corner.count), filled = 0
        for start in corner.indices where twin[start] < 0 && !seen[start] {
            var loop: [Int] = [], h = start, simple = true
            while !seen[h] {
                seen[h] = true
                loop.append(h)
                let v = Int(corner[QuadSurface.next(h)])
                if tangled[v] || leaving[v] < 0 { simple = false }
                guard leaving[v] >= 0 else { break }
                h = Int(leaving[v])
            }
            guard simple, h == start, loop.count >= 3 else { continue }
            var around = 0.0, middle = D3.zero, coarse = 0.0
            for h in loop {
                let a = position[Int(corner[h])]
                around += QuadMath.length(position[Int(corner[QuadSurface.next(h)])] - a)
                middle += a
                coarse += size[Int(corner[h])]
            }
            guard around < limit, around * around / (4 * .pi) < 0.02 * area else { continue }
            if let axis, loop.allSatisfy({ position[Int(corner[$0])][axis] == 0 }) { continue }
            let hub = Int32(position.count)
            position.append(middle / Double(loop.count))
            size.append(coarse / Double(loop.count))
            for h in loop {
                corner += [corner[QuadSurface.next(h)], corner[h], hub]
                marked += [false, false, false]
            }
            filled += 1
        }
        return filled
    }

    /// Give every fan of triangles around a vertex its own vertex, so that none is a pinch point.
    private mutating func separateFans() {
        let twin = QuadSurface.twins(corner, vertices: position.count)
        var done = [Bool](repeating: false, count: corner.count), taken = [Bool](repeating: false, count: position.count)
        for seed in corner.indices where !done[seed] {
            let v = Int(corner[seed])
            var fan = [seed], h = seed
            // Counterclockwise to the border or back to the start, then the other way if a border stopped it.
            while true {
                let g = Int(twin[QuadSurface.prev(h)])
                if g < 0 || g == seed { h = g; break }
                fan.append(g)
                h = g
            }
            if h < 0 {
                h = seed
                while twin[h] >= 0 {
                    h = QuadSurface.next(Int(twin[h]))
                    fan.append(h)
                }
            }
            for h in fan { done[h] = true }
            if taken[v] {
                for h in fan { corner[h] = Int32(position.count) }
                position.append(position[v])
                size.append(size[v])
            }
            taken[v] = true
        }
    }

    /// Remesh shell by shell and number the results together.
    mutating func run(_ request: Request, tally: inout Tally) throws -> Built {
        var area = 0.0
        for t in 0..<corner.count / 3 {
            let a = position[Int(corner[3 * t])], b = position[Int(corner[3 * t + 1])], c = position[Int(corner[3 * t + 2])]
            area += QuadMath.length(QuadMath.cross(b - a, c - a)) / 2
        }
        guard area > 0 else {
            throw ModelingError(axis == nil ? "The surface to retopologize has no area" : "Nothing lies on the positive side of the symmetry plane")
        }
        // With a mirror plane each half carries half the quads.
        let edge = request.quads.map { (area / (Double($0) / (axis == nil ? 1 : 2))).squareRoot() } ?? request.edge!
        guard area / (edge * edge) <= Double(QuadRemesher.maximumQuads) * (axis == nil ? 1 : 0.5) else {
            throw ModelingError("edgeLength \(Float(edge * scale)) asks for about \(Int(area / (edge * edge)) * (axis == nil ? 1 : 2)) quads; "
                + "at most \(QuadRemesher.maximumQuads) are built")
        }
        tally.filledHoles = fillHoles(shorterThan: 4 * edge, area: area)
        separateFans()

        // Closed shells that are inside out are turned for the work and turned back at the end.
        var whole = QuadSurface(position: position, corner: corner, size: size)
        var turned: [Bool] = []
        for shell in whole.shells() {
            var volume = 0.0, closed = true
            for t in shell {
                let h = 3 * Int(t)
                if whole.twin[h] < 0 || whole.twin[h + 1] < 0 || whole.twin[h + 2] < 0 { closed = false }
                volume += QuadMath.dot(position[Int(corner[h])], QuadMath.cross(position[Int(corner[h + 1])], position[Int(corner[h + 2])]))
            }
            turned.append(closed && volume < 0)
            guard closed && volume < 0 else { continue }
            for t in shell {
                let h = 3 * Int(t)
                corner.swapAt(h + 1, h + 2)
                marked.swapAt(h, h + 2)
            }
        }
        if turned.contains(true) { whole = QuadSurface(position: position, corner: corner, size: size) }
        if request.sharp { whole.markCreases(angle: request.sharpAngle, marked: marked, shortest: 1.5 * edge) }

        var built = Built()
        for (index, list) in whole.shells().enumerated() {
            let shell = whole.extracting(list)
            let own = (0..<shell.triangleCount).reduce(0) { $0 + shell.area($1) }, wanted = own / (edge * edge)
            guard wanted >= 2 else {
                tally.droppedShells += 1
                continue
            }
            tally.shells += 1
            for v in 0..<shell.vertexCount { keptSamples.append(shell.position[v]) }
            for t in 0..<shell.triangleCount {
                keptSamples.append((0..<3).reduce(D3.zero) { $0 + shell.position[Int(shell.corner[3 * t + $1])] } / 3)
            }
            // A piece too small for the edge length still gets the fewest quads that close it.
            let least = axis == nil ? 6 : 3
            let plan = QuadPlan(quads: request.quads == nil && wanted >= Double(least) ? nil : max(least, Int(wanted.rounded())), edge: edge,
                                adaptive: request.adaptive, guides: request.guides, threads: request.threads)
            let outcome = try Self.attempt(shell, plan, number: index)
            tally.repairedFaces += outcome.repaired
            let base = built.position.count
            built.position += outcome.position
            built.onPlane += [Bool](repeating: false, count: outcome.position.count)
            for (f, quad) in outcome.faces.enumerated() {
                let face = (0..<(quad[3] < 0 ? 3 : 4)).map { base + Int(quad[$0]) }
                for k in face.indices {
                    let a = face[k], b = face[(k + 1) % face.count], line = outcome.lines[f] >> UInt8(k)
                    if line & 17 == 1 { built.sharp.append((a, b)) }
                    if let axis, line & 16 != 0, abs(built.position[a][axis]) < 1e-6, abs(built.position[b][axis]) < 1e-6 {
                        (built.onPlane[a], built.onPlane[b]) = (true, true)
                    }
                }
                built.faces.append(turned[index] ? face.reversed() : face)
            }
        }
        guard !built.faces.isEmpty else { throw ModelingError("Every piece of the surface is smaller than two quads of that size") }
        return built
    }

    /// One shell, with second tries: a grid that would not close, or closed badly,
    /// is laid out again without its creases, then with a few more quads.
    private static func attempt(_ shell: QuadSurface, _ plan: QuadPlan, number: Int) throws -> QuadOutcome {
        var plain = shell
        plain.feature = plain.twin.map { $0 < 0 }
        plain.refreshOutgoing()
        let creased = shell.feature != plain.feature
        var best: QuadOutcome?, failure = ""
        for step in 0..<3 where step == 0 || best == nil || best!.repaired > max(8, best!.faces.count / 100) {
            if step == 1 && !creased { continue }
            var trial = plan
            if step == 2 {
                trial.quads = plan.quads.map { $0 + max(2, $0 / 8) }
                trial.edge = plan.edge / 1.06
            }
            do {
                let outcome = try QuadRemesher.run(step == 0 ? shell : plain, plan: trial)
                guard clean(outcome) else {
                    failure = "its quads did not close"
                    continue
                }
                if best == nil || outcome.repaired < best!.repaired { best = outcome }
            } catch let error as ModelingError { failure = error.description }
        }
        guard let best else { throw ModelingError("Piece \(number) of the surface could not be laid out in quads: \(failure). Try another quad count") }
        return best
    }

    /// Whether no side is used twice the same way and no face touches a vertex twice.
    private static func clean(_ outcome: QuadOutcome) -> Bool {
        guard !outcome.faces.isEmpty else { return false }
        var used = Set<SIMD2<Int32>>()
        for quad in outcome.faces {
            let count = quad[3] < 0 ? 3 : 4
            for k in 0..<count {
                let a = quad[k], b = quad[(k + 1) % count]
                if a == b || !used.insert(SIMD2(a, b)).inserted { return false }
            }
            if count == 4, quad[0] == quad[2] || quad[1] == quad[3] { return false }
        }
        return true
    }
}
