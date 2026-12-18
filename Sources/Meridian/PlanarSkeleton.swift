import Foundation

/// The roof over a planar area: its outline moved inward at unit speed, each
/// edge along its own normal, as a straight skeleton moves it (Aichholzer and
/// Aurenhammer 1995). Events are taken in time order (Felkel and Obdržálek 1998):
/// an edge event drops an edge that has shrunk to nothing and joins its
/// neighbours; a split event cuts the outline where a reflex corner reaches an
/// edge across a thin part, and the same event joins a hole to its outline when
/// the two meet; a loop that has closed to a line or a point ends there.
///
/// Events that fall at the same time and place within the shape-relative
/// tolerance are resolved together as one multi-way event: all converging
/// vertices land on one roof point, split edges are cut there, and the surviving
/// incoming and outgoing edges are paired in anticlockwise cyclic order so the
/// roof meets at a single vertex without order or hash dependence.
///
/// The roof is cut at the given inset levels. Each piece is the part of one
/// original edge's skeleton face between two levels, so inset and height vary
/// together across it and it is planar. Points carry their inset (the time the
/// outline passed them); the caller turns insets into heights.
struct PlanarSkeleton {
    struct Face {
        /// Roof points, anticlockwise seen from +Z.
        var points: [Int]
        /// The original edge the face rises from: loop and index of its first point.
        var loop: Int
        var edge: Int
        /// Between levels `slab` and `slab + 1`.
        var slab: Int
    }

    /// Roof points and the inset at which the moving outline passes each.
    private(set) var points: [D2] = []
    private(set) var times: [Double] = []
    private(set) var faces: [Face] = []
    /// Roof edges to shade sharp: corners carried up the roof, and ridges where two sides meet.
    private(set) var creases: [(Int, Int)] = []
    /// The roof point of each original point of each loop, at inset 0.
    private(set) var start: [[Int]] = []
    /// What is left of the outline at the last level: loops of roof points, material on their left.
    private(set) var top: [[Int]] = []
    /// The smallest inset at which the outline split, met a hole or closed up, when below the last level.
    private(set) var narrowest: Double?
    /// The loops the roof stands on: the given loops without repeated points and zero-width spikes.
    let loops: [PlanarLoop]

    // MARK: Wavefront

    private struct Mover {
        /// Position at time `start`; it moves at `velocity` from then on.
        var origin: D2
        var start: Double
        var velocity: D2
        /// The edge lines before and after this vertex.
        var inLine, outLine: Int
        var prev, next: Int
        /// The roof point at `start`.
        var point: Int
        /// The face being built under the edge from this vertex to the next.
        var outFace: Int
        var alive = true
        var reflex: Bool
        /// The two lines meet head on: the material between them is gone.
        var ridge: Bool
        var sharp: Bool
    }

    private struct Event: Comparable {
        var time: Double
        /// 0 edge event of edge a→b; 1 reflex vertex a reaching edge b→c; 2 ridge collapse along a→b.
        var kind: Int
        var a, b, c: Int
        var order: Int
        static func < (l: Event, r: Event) -> Bool {
            if l.time != r.time { return l.time < r.time }
            if l.kind != r.kind { return l.kind < r.kind }
            return l.order < r.order
        }
    }

    /// One half-edge entering or leaving a simultaneous event point.
    private struct Ray {
        /// True when the edge leaves the meeting point (material on its left); false when it arrives.
        var isOut: Bool
        /// Anticlockwise angle of the ray pointing away from the meeting point, in [0, 2*pi).
        var angle: Double
        /// Supporting line index.
        var line: Int
        /// The living mover at the far end of this half-edge (`prev` when incoming, `next` when outgoing).
        var peer: Int
        /// The roof face built under this edge.
        var face: Int
        /// Cluster mover that owned this half-edge, or -1 when it came from splitting an edge.
        var owner: Int
    }

    /// A binary min-heap of events; ties fall to insertion order, so runs repeat exactly.
    private struct Queue {
        var items: [Event] = []
        mutating func push(_ e: Event) {
            items.append(e)
            var i = items.count - 1
            while i > 0 {
                let parent = (i - 1) / 2
                guard items[i] < items[parent] else { break }
                items.swapAt(i, parent)
                i = parent
            }
        }
        mutating func pop() -> Event? {
            guard !items.isEmpty else { return nil }
            let top = items[0]
            let last = items.removeLast()
            if !items.isEmpty {
                items[0] = last
                var i = 0
                while true {
                    let l = 2 * i + 1, r = l + 1
                    var m = i
                    if l < items.count && items[l] < items[m] { m = l }
                    if r < items.count && items[r] < items[m] { m = r }
                    guard m != i else { break }
                    items.swapAt(i, m)
                    i = m
                }
            }
            return top
        }
        var first: Event? { items.first }
    }

    private var movers: [Mover] = []
    private var queue = Queue()
    private var order = 0
    private var reflexes: [Int] = []
    private var lineOrigin: [D2] = [], lineDirection: [D2] = [], lineNormal: [D2] = [], lineOffset: [Double] = []
    private var lineOwner: [(loop: Int, edge: Int)] = []
    private var segments: [[(Int, Int)]] = []
    private var faceInfo: [(loop: Int, edge: Int, slab: Int)] = []
    private var alias: [Int] = []
    /// True for points created solely to slice the roof at an inset level; kept distinct during welding.
    private var slabPoint: [Bool] = []
    private var center = D2(0, 0)
    private var extent = 1.0
    /// Distances below this are taken as zero.
    private var tolerance = 0.0
    /// Points and event times this close count as meeting simultaneously.
    private var near = 0.0
    private var limit = 0.0

    /// Build the roof of `area` up to the last of `levels` (rising insets, the first above 0).
    init(_ area: PlanarArea, levels: [Double]) throws {
        var low = D2(repeating: .infinity), high = D2(repeating: -.infinity)
        for loop in area.loops { for p in loop.points { low = pointwiseMin(low, p); high = pointwiseMax(high, p) } }
        let extent = max(high.x - low.x, high.y - low.y, levels.last ?? 0, 1e-12)
        let cleanTolerance = extent * 1e-11
        loops = area.loops.compactMap { Self.cleaned($0, tolerance: cleanTolerance) }
        self.extent = extent
        center = (low + high) / 2
        // Default to 1e-11 so exact simultaneous events merge while float-rounded coordinates stay exact in Double.
        // If input rounding happens to sit right on top of 1e-11, retry at a fixed ordered list of wider/tighter scales.
        var lastError: Error = ModelingError("The bevel's roof did not close")
        let factors = [1e-11, 1e-13, 1e-9, 1e-7]
        for (attempt, factor) in factors.enumerated() {
            if attempt > 0 { reset() }
            tolerance = extent * min(factor, 1e-11)
            near = extent * factor
            limit = (levels.last ?? 0) + near
            do {
                try run(levels: levels)
                return
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private mutating func reset() {
        points.removeAll(); times.removeAll(); faces.removeAll(); creases.removeAll()
        start.removeAll(); top.removeAll(); narrowest = nil
        movers.removeAll(); queue = Queue(); order = 0; reflexes.removeAll()
        lineOrigin.removeAll(); lineDirection.removeAll(); lineNormal.removeAll(); lineOffset.removeAll()
        lineOwner.removeAll(); segments.removeAll(); faceInfo.removeAll(); alias.removeAll(); slabPoint.removeAll()
    }

    /// The loop without repeated points, and without spikes whose two sides fold back onto each other.
    static func cleaned(_ loop: PlanarLoop, tolerance: Double) -> PlanarLoop? {
        var points = loop.points, corners = loop.corners
        var changed = true
        while changed && points.count >= 3 {
            changed = false
            var i = 0
            while i < points.count && points.count >= 3 {
                let n = points.count
                let a = points[(i + n - 1) % n], b = points[i], c = points[(i + 1) % n]
                let d1 = b - a, d2 = c - b
                let l1 = length2(d1).squareRoot(), l2 = length2(d2).squareRoot()
                let spike = l1 > tolerance && l2 > tolerance && (d1 * d2).sum() < 0
                    && abs(d1.x * d2.y - d1.y * d2.x) <= 1e-9 * l1 * l2
                if l2 <= tolerance || spike {
                    let keep = l2 <= tolerance ? corners[i] || corners[(i + 1) % n] : corners[(i + n - 1) % n]
                    points.remove(at: i)
                    corners.remove(at: i)
                    if l2 <= tolerance, !points.isEmpty { corners[i % points.count] = keep }
                    changed = true
                } else {
                    i += 1
                }
            }
        }
        guard points.count >= 3, abs(PlanarLoop(points).doubledArea) > tolerance * tolerance else { return nil }
        return PlanarLoop(points, corners: corners)
    }

    // MARK: Building

    private mutating func run(levels: [Double]) throws {
        // Lines, one per original edge, in coordinates about the area's center.
        for (l, loop) in loops.enumerated() {
            let n = loop.points.count
            var ids: [Int] = []
            for i in 0..<n {
                let a = loop.points[i] - center, b = loop.points[(i + 1) % n] - center
                let d = (b - a) / length2(b - a).squareRoot(), normal = D2(-d.y, d.x)
                lineOrigin.append(a)
                lineDirection.append(d)
                lineNormal.append(normal)
                lineOffset.append((normal * a).sum())
                lineOwner.append((l, i))
                ids.append(addPoint(a, 0))
            }
            start.append(ids)
        }
        // Movers, one per original point, and the first slab's faces.
        var first = 0
        for (l, loop) in loops.enumerated() {
            let n = loop.points.count
            for i in 0..<n {
                let inLine = first + (i + n - 1) % n, outLine = first + i
                let (velocity, ridge) = motion(inLine, outLine)
                movers.append(Mover(origin: loop.points[i] - center, start: 0, velocity: velocity, inLine: inLine, outLine: outLine,
                                    prev: first + (i + n - 1) % n, next: first + (i + 1) % n, point: start[l][i],
                                    outFace: -1, reflex: isReflex(inLine, outLine), ridge: ridge, sharp: loop.corners[i]))
            }
            first += n
        }
        openFaces(slab: 0)
        for v in movers.indices { scheduleEdge(v, at: 0) }
        for v in movers.indices where movers[v].reflex && !movers[v].ridge {
            reflexes.append(v)
            scheduleSplit(v, at: 0)
        }
        var handled = 0
        var now = 0.0
        let budget = 64 * movers.count + 4096
        for (k, level) in levels.enumerated() {
            let levelCutoff = level + near
            while let topEvent = queue.first, topEvent.time <= levelCutoff {
                _ = queue.pop()
                guard current(topEvent) else { continue }
                let t0 = topEvent.time
                let cutoff = min(t0 + near, levelCutoff)
                // Fast path: no other queued event falls within `near` of `topEvent`.
                while let peek = queue.first, peek.time <= cutoff, !current(peek) { _ = queue.pop() }
                if queue.first.map({ $0.time > cutoff }) ?? true {
                    let t = min(max(t0, now), level)
                    if topEvent.kind == 2 {
                        handled += 1
                        guard handled <= budget else { throw ModelingError("The bevel's inset did not settle") }
                        now = t
                        edgeEvent(topEvent.a, topEvent.b, t)
                        continue
                    }
                    let p = eventPoint(topEvent)
                    if topEvent.kind == 0 {
                        let a = topEvent.a, b = topEvent.b
                        if movers[a].prev == b {
                            handled += 1
                            guard handled <= budget else { throw ModelingError("The bevel's inset did not settle") }
                            now = t
                            vanish(a, at: t)
                            continue
                        }
                        let pa = movers[a].prev, nb = movers[b].next
                        if !nearVertex(pa, to: p, at: t) && !nearVertex(nb, to: p, at: t)
                            && !edgeCollapsesSoon(pa, a, at: t) && !edgeCollapsesSoon(b, nb, at: t)
                            && !anyReflexNear(p, at: t, excluding: a, and: b) {
                            handled += 1
                            guard handled <= budget else { throw ModelingError("The bevel's inset did not settle") }
                            now = t
                            edgeEvent(a, b, t)
                            continue
                        }
                    } else {
                        let v = topEvent.a, a = topEvent.b, b = topEvent.c
                        let rA = near * max(1, length2(movers[a].velocity).squareRoot())
                        let rB = near * max(1, length2(movers[b].velocity).squareRoot())
                        if length2(position(a, t) - p) > rA * rA && length2(position(b, t) - p) > rB * rB
                            && !anyOtherVertexOrEdgeNear(p, at: t, excludingVertex: v, excludingEdge: a) {
                            handled += 1
                            guard handled <= budget else { throw ModelingError("The bevel's inset did not settle") }
                            now = t
                            singleSplit(v, a, b, at: t)
                            continue
                        }
                    }
                    if try resolveCluster([topEvent], points: [p], at: t) {
                        handled += 1
                        guard handled <= budget else { throw ModelingError("The bevel's inset did not settle") }
                        now = t
                    }
                    continue
                }
                var batch = [topEvent]
                while let e = queue.first, e.time <= cutoff {
                    _ = queue.pop()
                    if current(e) { batch.append(e) }
                }
                var local: [Event] = []
                for e in batch where e.kind != 2 { local.append(e) }
                if local.isEmpty {
                    // Only long ridge collapses remain at this instant: pick the earliest, then leftmost.
                    let chosen = batch.min { a, b in
                        if abs(a.time - b.time) > tolerance * 1e-3 { return a.time < b.time }
                        let pa = eventPoint(a), pb = eventPoint(b)
                        if abs(pa.x - pb.x) > tolerance { return pa.x < pb.x }
                        if abs(pa.y - pb.y) > tolerance { return pa.y < pb.y }
                        return a.order < b.order
                    }!
                    for e in batch where e.order != chosen.order { queue.push(e) }
                    handled += 1
                    guard handled <= budget else { throw ModelingError("The bevel's inset did not settle") }
                    let t = min(max(chosen.time, now), level)
                    now = t
                    edgeEvent(chosen.a, chosen.b, t)
                    continue
                }
                // Defer long ridge collapses until local simultaneous events finish.
                for e in batch where e.kind == 2 { queue.push(e) }
                let eventPoints = local.map { eventPoint($0) }
                let (chosenIndices, restIndices) = pickCluster(local, points: eventPoints)
                for i in restIndices { queue.push(local[i]) }
                let cluster = chosenIndices.map { local[$0] }
                let clusterPoints = chosenIndices.map { eventPoints[$0] }
                let tMax = cluster.reduce(t0) { max($0, $1.time) }
                let t = min(max(tMax, now), level)
                // Fast path: a single non-ridge edge event with no neighbouring vertex or reflex corner at the meeting point.
                if cluster.count == 1, cluster[0].kind == 0 {
                    let a = cluster[0].a, b = cluster[0].b, p = clusterPoints[0]
                    if movers[a].prev == b {
                        handled += 1
                        guard handled <= budget else { throw ModelingError("The bevel's inset did not settle") }
                        now = t
                        vanish(a, at: t)
                        continue
                    }
                    let pa = movers[a].prev, nb = movers[b].next
                    let closeNeighbor = nearVertex(pa, to: p, at: t) || nearVertex(nb, to: p, at: t)
                        || edgeCollapsesSoon(pa, a, at: t) || edgeCollapsesSoon(b, nb, at: t)
                    if !closeNeighbor && !anyReflexNear(p, at: t, excluding: a, and: b) {
                        handled += 1
                        guard handled <= budget else { throw ModelingError("The bevel's inset did not settle") }
                        now = t
                        edgeEvent(a, b, t)
                        continue
                    }
                }
                if try resolveCluster(cluster, points: clusterPoints, at: t) {
                    handled += 1
                    guard handled <= budget else { throw ModelingError("The bevel's inset did not settle") }
                    now = t
                }
            }
            let isLast = k == levels.count - 1
            now = level
            closeFaces(at: level)
            if isLast { collectTop() } else { openFaces(slab: k + 1) }
        }
        try finish()
    }

    private func eventPoint(_ e: Event) -> D2 {
        let t = max(e.time, 0)
        if e.kind == 1 { return position(e.a, t) }
        let a = e.a, b = e.b
        if movers[b].ridge && !movers[a].ridge { return position(a, t) }
        if movers[a].ridge && !movers[b].ridge { return position(b, t) }
        // Prefer the slower-moving vertex so very sharp corners do not amplify tiny time rounding.
        let sa = length2(movers[a].velocity), sb = length2(movers[b].velocity)
        if sa > 16 * max(sb, 1) { return position(b, t) }
        if sb > 16 * max(sa, 1) { return position(a, t) }
        return (position(a, t) + position(b, t)) / 2
    }

    /// Group simultaneous local events into spatial clusters (within `near`) by an x-sweep, also linking
    /// collapsing edge events that share a vertex, then pick the earliest cluster (ties by position).
    private func pickCluster(_ events: [Event], points: [D2]) -> ([Int], [Int]) {
        let n = events.count
        if n <= 1 { return (Array(0..<n), []) }
        let r2 = near * near
        var parent = Array(0..<n)
        func find(_ x: Int) -> Int {
            var r = x
            while parent[r] != r { r = parent[r] }
            var k = x
            while parent[k] != r { let nx = parent[k]; parent[k] = r; k = nx }
            return r
        }
        func unite(_ x: Int, _ y: Int) {
            let rx = find(x), ry = find(y)
            if rx != ry { parent[max(rx, ry)] = min(rx, ry) }
        }
        let sorted = (0..<n).sorted {
            if points[$0].x != points[$1].x { return points[$0].x < points[$1].x }
            if points[$0].y != points[$1].y { return points[$0].y < points[$1].y }
            return $0 < $1
        }
        for pos in 0..<n {
            let i = sorted[pos], pi = points[i]
            var next = pos + 1
            while next < n && points[sorted[next]].x - pi.x <= near {
                let j = sorted[next]
                if length2(points[j] - pi) <= r2 { unite(i, j) }
                next += 1
            }
        }
        var ownerOfVertex: [Int: Int] = [:]
        for i in 0..<n where events[i].kind == 0 {
            for v in [events[i].a, events[i].b] {
                if let first = ownerOfVertex[v] { unite(first, i) } else { ownerOfVertex[v] = i }
            }
        }
        var groups: [Int: [Int]] = [:], roots: [Int] = []
        for i in 0..<n {
            let r = find(i)
            if groups[r] == nil { roots.append(r) }
            groups[r, default: []].append(i)
        }
        roots.sort()
        var bestRoot = roots[0], bestTime = Double.infinity, bestMean = D2(repeating: .infinity)
        let timeTie = tolerance * 1e-3
        for r in roots {
            let members = groups[r]!
            var minT = Double.infinity, sum = D2(0, 0)
            for i in members {
                if events[i].time < minT { minT = events[i].time }
                sum += points[i]
            }
            let mean = sum / Double(members.count)
            let betterTime = minT < bestTime - timeTie
            let sameTime = abs(minT - bestTime) <= timeTie
            let betterPos = mean.x < bestMean.x - tolerance || (abs(mean.x - bestMean.x) <= tolerance && mean.y < bestMean.y)
            if betterTime || (sameTime && betterPos) {
                bestTime = minT
                bestMean = mean
                bestRoot = r
            }
        }
        let chosen = groups[bestRoot]!
        var rest: [Int] = []
        rest.reserveCapacity(n - chosen.count)
        for i in 0..<n where find(i) != bestRoot { rest.append(i) }
        return (chosen, rest)
    }

    private func nearVertex(_ v: Int, to p: D2, at t: Double) -> Bool {
        movers[v].alive && length2(position(v, t) - p) <= near * near
    }

    private func edgeCollapsesSoon(_ v: Int, _ w: Int, at t: Double) -> Bool {
        guard movers[v].alive, movers[w].alive, movers[v].next == w else { return false }
        guard !movers[v].ridge && !movers[w].ridge else {
            return length2(position(w, t) - position(v, t)) <= near * near
        }
        let d = lineDirection[movers[v].outLine]
        let length = ((position(w, t) - position(v, t)) * d).sum()
        if length <= near { return true }
        let rate = ((movers[w].velocity - movers[v].velocity) * d).sum()
        return rate < -1e-12 && length / -rate <= near
    }

    private func anyOtherVertexOrEdgeNear(_ p: D2, at t: Double, excludingVertex v: Int, excludingEdge ea: Int) -> Bool {
        let r2 = near * near
        for u in movers.indices where movers[u].alive {
            if u != v {
                let pu = position(u, t)
                if abs(pu.x - p.x) <= near && abs(pu.y - p.y) <= near && length2(pu - p) <= r2 { return true }
            }
            if u != ea && u != v && movers[u].next != v {
                let line = movers[u].outLine, n = lineNormal[line]
                if abs((n * p).sum() - lineOffset[line] - t) <= near {
                    let d = lineDirection[line], pa = position(u, t), pb = position(movers[u].next, t)
                    let length = ((pb - pa) * d).sum(), along = ((p - pa) * d).sum()
                    if along > near && along < length - near { return true }
                }
            }
        }
        return false
    }

    private mutating func singleSplit(_ v: Int, _ a: Int, _ b: Int, at t: Double) {
        let id = advance(v, to: t)
        let before = movers[v].prev, after = movers[v].next
        narrowed(t)
        let va = newMover(at: id, time: t, inLine: movers[a].outLine, outLine: movers[v].outLine, outFace: movers[v].outFace, sharpFrom: false)
        let vb = newMover(at: id, time: t, inLine: movers[v].inLine, outLine: movers[a].outLine, outFace: movers[a].outFace, sharpFrom: false)
        movers[v].alive = false
        link(a, va)
        link(va, after)
        link(before, vb)
        link(vb, b)
        settle([va, vb], at: t)
    }

    private func anyReflexNear(_ p: D2, at t: Double, excluding a: Int, and b: Int) -> Bool {
        let r2 = near * near
        for r in reflexes where movers[r].alive && r != a && r != b {
            let pr = position(r, t)
            if abs(pr.x - p.x) <= near && abs(pr.y - p.y) <= near && length2(pr - p) <= r2 { return true }
        }
        return false
    }

    private mutating func addPoint(_ p: D2, _ t: Double, slab: Bool = false) -> Int {
        points.append(p)
        times.append(t)
        alias.append(points.count - 1)
        slabPoint.append(slab)
        return points.count - 1
    }

    private func motion(_ a: Int, _ b: Int) -> (D2, Bool) {
        let n1 = lineNormal[a], n2 = lineNormal[b], c = (n1 * n2).sum()
        if 1 + c < 1e-10 { return (D2(0, 0), true) }
        return ((n1 + n2) / (1 + c), false)
    }

    private func isReflex(_ a: Int, _ b: Int) -> Bool {
        let d1 = lineDirection[a], d2 = lineDirection[b]
        return d1.x * d2.y - d1.y * d2.x < 0
    }

    private func position(_ v: Int, _ t: Double) -> D2 { movers[v].origin + movers[v].velocity * (t - movers[v].start) }

    private mutating func push(_ time: Double, _ kind: Int, _ a: Int, _ b: Int, _ c: Int) {
        queue.push(Event(time: time, kind: kind, a: a, b: b, c: c, order: order))
        order += 1
    }

    /// Queue the moment the edge from `v` to its next vertex shrinks to nothing, if it does by the last level.
    private mutating func scheduleEdge(_ v: Int, at now: Double) {
        let w = movers[v].next, d = lineDirection[movers[v].outLine]
        let pv = position(v, now), pw = position(w, now)
        let length = ((pw - pv) * d).sum()
        let rate = ((movers[w].velocity - movers[v].velocity) * d).sum()
        var time: Double?, kind = 0
        if rate < -1e-12 { time = now + max(length, 0) / -rate }
        else if length <= near { time = now }
        if collapsesNow(v, w, at: now) {
            time = now
            if movers[v].prev != w && length2(pw - pv) > near * near { kind = 2 }
        }
        guard let time, time <= limit else { return }
        push(time, kind, v, w, -1)
    }

    /// A ridge vertex stands where two lines meet head on, so the material along them is gone: the shorter of
    /// its two edges (the incoming one when they are equal) collapses at once, onto the ridge.
    private func collapsesNow(_ v: Int, _ w: Int, at now: Double) -> Bool {
        for r in [v, w] where movers[r].ridge {
            let p = position(r, now)
            let inLength = length2(position(movers[r].prev, now) - p), outLength = length2(position(movers[r].next, now) - p)
            if r == w ? inLength <= outLength : outLength < inLength { return true }
        }
        return false
    }

    /// When reflex vertex `v` reaches the edge from `a` to its next vertex, if it does by the last level.
    private func hit(_ v: Int, _ a: Int, at now: Double) -> Double? {
        let b = movers[a].next
        guard a != v, b != v, movers[v].alive, movers[a].alive, movers[b].alive else { return nil }
        let line = movers[a].outLine, normal = lineNormal[line], d = lineDirection[line]
        // A vertex already stands on its own two lines.
        guard line != movers[v].inLine, line != movers[v].outLine else { return nil }
        let p = position(v, now)
        let gap = (normal * p).sum() - lineOffset[line] - now
        let closing = 1 - (normal * movers[v].velocity).sum()
        // Allow up to `near` of overshoot in time (scaled by closing speed) so fast corners are never missed after a snap.
        guard closing > 1e-12, gap >= -near * max(closing, 1) else { return nil }
        let time = now + max(gap, 0) / closing
        guard time <= limit else { return nil }
        let h = position(v, time), pa = position(a, time), pb = position(b, time)
        let length = ((pb - pa) * d).sum(), along = ((h - pa) * d).sum()
        guard length >= -near, along >= -near, along <= length + near else { return nil }
        return time
    }

    /// Queue every edge reflex vertex `v` reaches by the last level. When an edge changes, `recheck` queues it
    /// again, so a stale event needs no new search.
    private mutating func scheduleSplit(_ v: Int, at now: Double) {
        for a in movers.indices where movers[a].alive {
            if let t = hit(v, a, at: now) { push(t, 1, v, a, movers[a].next) }
        }
    }

    /// After edges change, let every reflex vertex test the changed edges again.
    private mutating func recheck(edges: [Int], at now: Double) {
        reflexes.removeAll { !movers[$0].alive }
        for r in reflexes {
            for a in edges where movers[a].alive {
                if let t = hit(r, a, at: now) { push(t, 1, r, a, movers[a].next) }
            }
        }
    }

    /// An event holds while its edge still joins the same two living vertices, and a split event's vertex lives.
    /// A vertex never changes its path, so the same edge collapses or is reached at the same time.
    private func current(_ e: Event) -> Bool {
        guard movers[e.a].alive, movers[e.b].alive else { return false }
        if e.kind == 0 || e.kind == 2 { return movers[e.a].next == e.b }
        return movers[e.c].alive && movers[e.b].next == e.c && e.b != e.a && e.c != e.a
    }

    // MARK: Roof faces

    /// The roof point of `v` at time `t`: a new point on its path, or its last one when stationary or unchanged.
    private mutating func advance(_ v: Int, to t: Double, slab: Bool = false) -> Int {
        if t - movers[v].start <= tolerance || movers[v].ridge { return movers[v].point }
        let p = position(v, t)
        if length2(p - points[movers[v].point]) <= tolerance * tolerance { return movers[v].point }
        let id = addPoint(p, t, slab: slab)
        trace(v, movers[v].point, id)
        movers[v].point = id
        movers[v].origin = p
        movers[v].start = t
        return id
    }

    /// Record the piece of `v`'s path from point `a` to `b` on the faces either side of it.
    private mutating func trace(_ v: Int, _ a: Int, _ b: Int) {
        guard a != b else { return }
        segments[movers[movers[v].prev].outFace].append((a, b))
        segments[movers[v].outFace].append((b, a))
        if movers[v].sharp { creases.append((a, b)) }
    }

    /// End `v`'s path at point `id`, at time `t`.
    private mutating func land(_ v: Int, on id: Int, at t: Double) {
        if root(movers[v].point) == root(id) {
            movers[v].point = id
            movers[v].origin = points[id]
            movers[v].start = t
            return
        }
        if length2(points[movers[v].point] - points[id]) <= tolerance * tolerance { join(movers[v].point, id) }
        else { trace(v, movers[v].point, id) }
        movers[v].point = id
        movers[v].origin = points[id]
        movers[v].start = t
    }

    private mutating func join(_ a: Int, _ b: Int) {
        let ra = root(a), rb = root(b)
        if ra != rb { alias[max(ra, rb)] = min(ra, rb) }
    }

    private mutating func root(_ a: Int) -> Int {
        var r = a
        while alias[r] != r { r = alias[r] }
        var k = a
        while alias[k] != r { let next = alias[k]; alias[k] = r; k = next }
        return r
    }

    private mutating func openFaces(slab: Int) {
        for v in movers.indices where movers[v].alive {
            let id = segments.count
            let owner = lineOwner[movers[v].outLine]
            segments.append([(movers[v].point, movers[movers[v].next].point)])
            faceInfo.append((owner.loop, owner.edge, slab))
            movers[v].outFace = id
        }
    }

    private mutating func closeFaces(at level: Double) {
        for v in movers.indices where movers[v].alive { _ = advance(v, to: level, slab: true) }
        for v in movers.indices where movers[v].alive {
            segments[movers[v].outFace].append((movers[movers[v].next].point, movers[v].point))
        }
    }

    private mutating func collectTop() {
        var seen = [Bool](repeating: false, count: movers.count)
        for v in movers.indices where movers[v].alive && !seen[v] {
            var loop: [Int] = [], k = v
            repeat {
                seen[k] = true
                loop.append(movers[k].point)
                k = movers[k].next
            } while k != v && loop.count <= movers.count
            top.append(loop)
        }
    }

    // MARK: Events

    private mutating func narrowed(_ t: Double) {
        narrowest = min(narrowest ?? t, t)
    }

    private mutating func link(_ a: Int, _ b: Int) {
        movers[a].next = b
        movers[b].prev = a
    }

    private mutating func newMover(at id: Int, time t: Double, inLine: Int, outLine: Int, outFace: Int, sharpFrom: Bool) -> Int {
        let (velocity, ridge) = motion(inLine, outLine)
        if ridge { narrowed(t) }
        let d1 = lineDirection[inLine], d2 = lineDirection[outLine]
        let turn = abs(atan2(d1.x * d2.y - d1.y * d2.x, (d1 * d2).sum()))
        movers.append(Mover(origin: points[id], start: t, velocity: velocity, inLine: inLine, outLine: outLine, prev: -1, next: -1,
                            point: id, outFace: outFace, reflex: isReflex(inLine, outLine), ridge: ridge,
                            sharp: sharpFrom || turn > .pi / 6))
        return movers.count - 1
    }

    /// Number of vertices in the loop through `v`, counting up to three.
    private func loopSize(_ v: Int) -> Int {
        var k = movers[v].next, count = 1
        while k != v && count < 3 { k = movers[k].next; count += 1 }
        return count
    }

    /// A loop of two vertices has closed up into a line: it ends as a ridge.
    private mutating func vanish(_ v: Int, at t: Double) {
        let w = movers[v].next
        let pv = advance(v, to: t), pw = advance(w, to: t)
        segments[movers[v].outFace].append((pw, pv))
        segments[movers[w].outFace].append((pv, pw))
        if pv != pw { creases.append((pv, pw)) }
        movers[v].alive = false
        movers[w].alive = false
        narrowed(t)
    }

    private mutating func edgeEvent(_ v: Int, _ w: Int, _ t: Double) {
        let before = movers[v].prev, after = movers[w].next
        if before == w {
            vanish(v, at: t)
            return
        }
        let id: Int
        // An edge collapsing onto a ridge ends where its other vertex is: the ridge runs along the edge.
        if movers[w].ridge && !movers[v].ridge { id = advance(v, to: t) }
        else if movers[v].ridge && !movers[w].ridge { id = advance(w, to: t) }
        else if t - movers[v].start <= tolerance { id = movers[v].point }
        else if t - movers[w].start <= tolerance { id = movers[w].point }
        else { id = addPoint(eventPoint(Event(time: t, kind: 0, a: v, b: w, c: -1, order: 0)), t) }
        land(v, on: id, at: t)
        land(w, on: id, at: t)
        let n = newMover(at: id, time: t, inLine: movers[v].inLine, outLine: movers[w].outLine, outFace: movers[w].outFace,
                         sharpFrom: false)
        movers[v].alive = false
        movers[w].alive = false
        link(before, n)
        link(n, after)
        if loopSize(n) == 2 {
            vanish(n, at: t)
            return
        }
        scheduleEdge(before, at: t)
        scheduleEdge(n, at: t)
        if movers[n].reflex && !movers[n].ridge {
            reflexes.append(n)
            scheduleSplit(n, at: t)
        }
        recheck(edges: [before, n], at: t)
    }

    /// Resolve all vertices and split edges meeting in one cluster at time `t` as a single multi-way event.
    /// Returns true if the wavefront changed, or false when the corners are already separated and moving apart.
    private mutating func resolveCluster(_ events: [Event], points eventPts: [D2], at t: Double) throws -> Bool {
        let p: D2
        if eventPts.count == 1 {
            p = eventPts[0]
        } else {
            let orderedPts = eventPts.sorted { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
            var sum = D2(0, 0)
            for q in orderedPts { sum += q }
            p = sum / Double(orderedPts.count)
        }
        let r2 = near * near
        var inCluster = [Bool](repeating: false, count: movers.count)
        var members: [Int] = [], stack: [Int] = []
        func addMember(_ v: Int) {
            guard movers[v].alive, !inCluster[v] else { return }
            inCluster[v] = true
            members.append(v)
            stack.append(v)
        }
        var candidateSplits: [Int] = []
        var splitMark = [Bool](repeating: false, count: movers.count)
        func addSplit(_ a: Int) {
            guard movers[a].alive, !splitMark[a] else { return }
            splitMark[a] = true
            candidateSplits.append(a)
        }

        for e in events {
            if e.kind == 0 {
                addMember(e.a)
                addMember(e.b)
            } else {
                addMember(e.a)
                let a = e.b, b = e.c
                let rA = near * max(1, length2(movers[a].velocity).squareRoot())
                let rB = near * max(1, length2(movers[b].velocity).squareRoot())
                let nearA = length2(position(a, t) - p) <= rA * rA
                let nearB = length2(position(b, t) - p) <= rB * rB
                if nearA { addMember(a) }
                if nearB { addMember(b) }
                if !nearA && !nearB { addSplit(a) }
            }
        }
        for v in movers.indices where movers[v].alive && !inCluster[v] {
            let pv = position(v, t)
            if abs(pv.x - p.x) <= near && abs(pv.y - p.y) <= near && length2(pv - p) <= r2 { addMember(v) }
        }
        func expandMembers() {
            while let u = stack.popLast() {
                let pu = position(u, t)
                for v in movers.indices where movers[v].alive && !inCluster[v] {
                    let pv = position(v, t)
                    if abs(pv.x - pu.x) <= near && abs(pv.y - pu.y) <= near && length2(pv - pu) <= r2 { addMember(v) }
                }
                let prev = movers[u].prev, next = movers[u].next
                if !inCluster[prev] && edgeCollapsesSoon(prev, u, at: t) { addMember(prev) }
                if !inCluster[next] && edgeCollapsesSoon(u, next, at: t) { addMember(next) }
                // A non-ridge vertex whose two neighbours are both in the cluster is a 2-edge ear pinned at `p`.
                if !inCluster[prev] && !movers[prev].ridge && inCluster[movers[prev].prev] { addMember(prev) }
                if !inCluster[next] && !movers[next].ridge && inCluster[movers[next].next] { addMember(next) }
            }
        }
        expandMembers()
        // Any outside edge whose offset line passes right through `p` splits there too.
        for a in movers.indices where movers[a].alive && !inCluster[a] && !splitMark[a] {
            let b = movers[a].next
            guard !inCluster[b] else { continue }
            let line = movers[a].outLine, n = lineNormal[line], d = lineDirection[line]
            guard abs((n * p).sum() - lineOffset[line] - t) <= near else { continue }
            let pa = position(a, t), pb = position(b, t)
            let length = ((pb - pa) * d).sum(), along = ((p - pa) * d).sum()
            if along > near && along < length - near { addSplit(a) }
        }
        // A corner shared between two candidate split edges, or between a split edge and the cluster,
        // lies on both lines through `p` and therefore collapses into the cluster (unless it is a ridge).
        var changedSplits = true
        while changedSplits {
            changedSplits = false
            for a in candidateSplits where !inCluster[a] {
                let b = movers[a].next
                if inCluster[b] { continue }
                if (inCluster[movers[a].prev] || splitMark[movers[a].prev]) && !movers[a].ridge { addMember(a); changedSplits = true }
                if (inCluster[movers[b].next] || splitMark[b]) && !movers[b].ridge { addMember(b); changedSplits = true }
            }
            expandMembers()
        }
        members.sort()
        let splits = candidateSplits.filter { !inCluster[$0] && !inCluster[movers[$0].next] }.sorted()

        if members.count == 1 && splits.count == 1 {
            let v = members[0], a = splits[0]
            singleSplit(v, a, movers[a].next, at: t)
            return true
        }

        // Gather all surviving incoming and outgoing half-edges incident to `p`.
        var rays: [Ray] = [], collapsedEdges = 0
        for v in members {
            let prev = movers[v].prev, next = movers[v].next
            if inCluster[next] { collapsedEdges += 1 }
            if !inCluster[prev] {
                let line = movers[v].inLine
                rays.append(Ray(isOut: false, angle: angle0To2Pi(-lineDirection[line]), line: line,
                                peer: prev, face: movers[prev].outFace, owner: v))
            }
            if !inCluster[next] {
                let line = movers[v].outLine
                rays.append(Ray(isOut: true, angle: angle0To2Pi(lineDirection[line]), line: line,
                                peer: next, face: movers[v].outFace, owner: v))
            }
        }
        for a in splits {
            let b = movers[a].next, line = movers[a].outLine, face = movers[a].outFace, d = lineDirection[line]
            rays.append(Ray(isOut: false, angle: angle0To2Pi(-d), line: line, peer: a, face: face, owner: -1))
            rays.append(Ray(isOut: true, angle: angle0To2Pi(d), line: line, peer: b, face: face, owner: -1))
        }
        let vanishedLoop = collapsedEdges > 0 && hasClosedLoop(members, inCluster)

        // Pair incoming and outgoing rays anticlockwise: each OUT enters material and the next IN leaves it.
        var pairs: [(inRay: Ray, outRay: Ray)] = []
        if !rays.isEmpty {
            guard let ordered = orderRays(rays) else {
                if collapsedEdges == 0 && splits.isEmpty { return false }
                throw ModelingError("The bevel's roof did not close")
            }
            let count = ordered.count, startIndex = ordered[0].isOut ? 0 : 1
            pairs.reserveCapacity(count / 2)
            for i in stride(from: 0, to: count, by: 2) {
                pairs.append((ordered[(startIndex + i + 1) % count], ordered[(startIndex + i) % count]))
            }
        }

        // If nothing collapsed or split and every corner keeps its own edges, the corners are already moving apart.
        if collapsedEdges == 0 && splits.isEmpty && !vanishedLoop && !pairs.isEmpty {
            if pairs.allSatisfy({ $0.inRay.owner >= 0 && $0.inRay.owner == $0.outRay.owner }) { return false }
        }

        let id = clusterPoint(members: members, center: p, at: t)
        for v in members { land(v, on: id, at: t) }
        if vanishedLoop || !splits.isEmpty || pairs.count > 1 { narrowed(t) }
        for v in members { movers[v].alive = false }
        guard !pairs.isEmpty else { return true }

        var created: [Int] = []
        created.reserveCapacity(pairs.count)
        for (inRay, outRay) in pairs {
            let n = newMover(at: id, time: t, inLine: inRay.line, outLine: outRay.line, outFace: outRay.face, sharpFrom: false)
            link(inRay.peer, n)
            link(n, outRay.peer)
            created.append(n)
        }
        settle(created, at: t)
        return true
    }

    private func hasClosedLoop(_ members: [Int], _ inCluster: [Bool]) -> Bool {
        var seen = [Bool](repeating: false, count: movers.count)
        for v in members where !seen[v] && !inCluster[movers[v].prev] {
            var k = v
            while inCluster[k] && !seen[k] { seen[k] = true; k = movers[k].next }
        }
        return members.contains { !seen[$0] }
    }

    private mutating func clusterPoint(members: [Int], center p: D2, at t: Double) -> Int {
        // If two distinct members share a starting point near `p`, reuse it so landing both cannot
        // trace the same edge twice between separate pairs of faces.
        let mergeR = max(near * 100, tolerance * 100)
        for i in 0..<members.count {
            let pi = root(movers[members[i]].point)
            if length2(points[pi] - p) <= mergeR * mergeR {
                for j in (i + 1)..<members.count where root(movers[members[j]].point) == pi { return pi }
            }
        }
        for v in members where t - movers[v].start <= near || movers[v].ridge {
            if length2(points[movers[v].point] - p) <= tolerance * tolerance { return movers[v].point }
        }
        return addPoint(p, t)
    }

    private func angle0To2Pi(_ d: D2) -> Double {
        let a = atan2(d.y, d.x)
        return a < 0 ? a + 2 * .pi : a
    }

    /// Order `rays` anticlockwise so `OUT` and `IN` alternate around the meeting point.
    /// Nearly-parallel rays within `angleTol` are bucketed so rounding on anti-parallel edges cannot flip `OUT` and `IN`.
    private func orderRays(_ rays: [Ray]) -> [Ray]? {
        let sorted = rays.sorted { a, b in
            if a.angle != b.angle { return a.angle < b.angle }
            if a.isOut != b.isOut { return a.isOut }
            if a.line != b.line { return a.line < b.line }
            return a.peer < b.peer
        }
        for angleTol in [1e-5, 1e-8, 1e-11, 0.0] {
            if let result = alternate(sorted, angleTol: angleTol) { return result }
        }
        return nil
    }

    private func alternate(_ sorted: [Ray], angleTol: Double) -> [Ray]? {
        let n = sorted.count
        guard n >= 2 && n % 2 == 0 else { return nil }
        var buckets: [(outs: [Ray], ins: [Ray])] = [], firstAngles: [Double] = []
        for r in sorted {
            if let lastAngle = firstAngles.last, r.angle - lastAngle <= angleTol {
                if r.isOut { buckets[buckets.count - 1].outs.append(r) }
                else { buckets[buckets.count - 1].ins.append(r) }
            } else {
                firstAngles.append(r.angle)
                buckets.append(r.isOut ? ([r], []) : ([], [r]))
            }
        }
        if buckets.count > 1 && (sorted[0].angle + 2 * .pi) - firstAngles.last! <= angleTol {
            let last = buckets.removeLast()
            buckets[0].outs.append(contentsOf: last.outs)
            buckets[0].ins.append(contentsOf: last.ins)
        }
        for i in buckets.indices {
            buckets[i].outs.sort { $0.line != $1.line ? $0.line < $1.line : $0.peer < $1.peer }
            buckets[i].ins.sort { $0.line != $1.line ? $0.line < $1.line : $0.peer < $1.peer }
            if abs(buckets[i].outs.count - buckets[i].ins.count) > 1 { return nil }
        }
        // Start just before a bucket entering material (net +1), or in empty space when every bucket is balanced.
        let bCount = buckets.count
        let startBucket = buckets.indices.first { buckets[$0].outs.count - buckets[$0].ins.count == 1 } ?? 0
        var balance = 0
        var result: [Ray] = []
        result.reserveCapacity(n)
        for step in 0..<bCount {
            let b = buckets[(startBucket + step) % bCount]
            let diff = b.outs.count - b.ins.count
            if balance == 0 {
                guard diff == 0 || diff == 1 else { return nil }
                for k in 0..<b.ins.count { result.append(b.outs[k]); result.append(b.ins[k]) }
                if diff == 1 { result.append(b.outs.last!); balance = 1 }
            } else {
                guard diff == 0 || diff == -1 else { return nil }
                for k in 0..<b.outs.count { result.append(b.ins[k]); result.append(b.outs[k]) }
                if diff == -1 { result.append(b.ins.last!); balance = 0 }
            }
        }
        guard balance == 0, result.count == n else { return nil }
        for i in 0..<n where result[i].isOut == result[(i + 1) % n].isOut { return nil }
        return result
    }

    /// Schedule what new vertices make happen, or end their loops when only two vertices are left.
    private mutating func settle(_ created: [Int], at t: Double) {
        var changed: [Int] = []
        for n in created where movers[n].alive {
            if loopSize(n) == 2 {
                vanish(n, at: t)
                continue
            }
            changed += [movers[n].prev, n]
        }
        for e in changed where movers[e].alive { scheduleEdge(e, at: t) }
        for n in created where movers[n].alive && movers[n].reflex && !movers[n].ridge {
            reflexes.append(n)
            scheduleSplit(n, at: t)
        }
        recheck(edges: changed, at: t)
    }

    // MARK: Output

    private mutating func finish() throws {
        // Weld coincident event points so separate events at the same instant and place share one corner.
        // Slab-boundary points are excluded so a tiny surviving top loop right before collapse is never pinched.
        let weld = tolerance
        let order = points.indices.filter { !slabPoint[$0] }
            .sorted { points[$0].x != points[$1].x ? points[$0].x < points[$1].x : $0 < $1 }
        for (k, i) in order.enumerated() {
            var j = k + 1
            while j < order.count && points[order[j]].x - points[i].x <= weld {
                let other = order[j]
                if length2(points[other] - points[i]) <= weld * weld && abs(times[other] - times[i]) <= weld { join(i, other) }
                j += 1
            }
        }
        let map = alias.indices.map { root($0) }
        let pn = points.count
        var pieces: [(Int, Int)] = []
        pieces.reserveCapacity(16)
        faces.reserveCapacity(segments.count)
        for (f, list) in segments.enumerated() {
            pieces.removeAll(keepingCapacity: true)
            for (a, b) in list {
                let ra = map[a], rb = map[b]
                if ra != rb { pieces.append((ra, rb)) }
            }
            guard pieces.count >= 3 else { continue }
            let info = faceInfo[f]
            if pieces.count <= 8 {
                // Cancel any opposite pair inline without allocating a dictionary.
                var alive: UInt8 = 0
                for i in 0..<pieces.count { alive |= UInt8(1) << i }
                var remaining = pieces.count
                for i in 0..<pieces.count where (alive & (UInt8(1) << i)) != 0 {
                    let (a, b) = pieces[i]
                    for j in (i + 1)..<pieces.count where (alive & (UInt8(1) << j)) != 0 {
                        if pieces[j].0 == b && pieces[j].1 == a {
                            alive &= ~(UInt8(1) << i)
                            alive &= ~(UInt8(1) << j)
                            remaining -= 2
                            break
                        }
                    }
                }
                guard remaining >= 3 else { continue }
                let pc = pieces.count
                for s in 0..<pc where (alive & (UInt8(1) << s)) != 0 {
                    var polygon: [Int] = []
                    polygon.reserveCapacity(remaining)
                    var k = s
                    while (alive & (UInt8(1) << k)) != 0 {
                        alive &= ~(UInt8(1) << k)
                        polygon.append(pieces[k].0)
                        let here = pieces[k].1
                        var first = -1, multiple = false
                        for j in 0..<pc where (alive & (UInt8(1) << j)) != 0 && pieces[j].0 == here {
                            if first < 0 { first = j } else { multiple = true; break }
                        }
                        if first < 0 { break }
                        if !multiple { k = first; continue }
                        let back = points[pieces[k].0] - points[here], startAngle = atan2(back.y, back.x)
                        var best = -1, bestSweep = Double.infinity
                        for j in 0..<pc where (alive & (UInt8(1) << j)) != 0 && pieces[j].0 == here {
                            let d = points[pieces[j].1] - points[here]
                            var a = startAngle - atan2(d.y, d.x)
                            while a <= 0 { a += 2 * .pi }
                            if a < bestSweep { bestSweep = a; best = j }
                        }
                        k = best
                    }
                    guard pieces[k].1 == pieces[s].0 || polygon.count < 3 else {
                        throw ModelingError("The bevel's roof did not close")
                    }
                    if polygon.count >= 3 { appendSimpleFaces(polygon, info: info) }
                }
                continue
            }
            // Cancel opposite directed edges inside larger faces using counts.
            var counts: [Int: Int] = [:]
            let raw = pieces
            pieces.removeAll(keepingCapacity: true)
            for (ra, rb) in raw { counts[ra * pn + rb, default: 0] += 1 }
            var outgoing: [Int: [Int]] = [:]
            for (ra, rb) in raw {
                let fwd = ra * pn + rb, rev = rb * pn + ra
                let cFwd = counts[fwd] ?? 0
                guard cFwd > 0 else { continue }
                let cRev = counts[rev] ?? 0
                if cRev > 0 { counts[fwd] = cFwd - 1; counts[rev] = cRev - 1; continue }
                counts[fwd] = cFwd - 1
                outgoing[ra, default: []].append(pieces.count)
                pieces.append((ra, rb))
            }
            var used = [Bool](repeating: false, count: pieces.count)
            for s in pieces.indices where !used[s] {
                var polygon: [Int] = [], k = s
                while !used[k] {
                    used[k] = true
                    polygon.append(pieces[k].0)
                    let here = pieces[k].1
                    let choices = (outgoing[here] ?? []).filter { !used[$0] }
                    if choices.isEmpty { break }
                    if choices.count == 1 { k = choices[0]; continue }
                    let back = points[pieces[k].0] - points[here], start = atan2(back.y, back.x)
                    k = choices.min { x, y in
                        func sweep(_ c: Int) -> Double {
                            let d = points[pieces[c].1] - points[here]
                            var a = start - atan2(d.y, d.x)
                            while a <= 0 { a += 2 * .pi }
                            return a
                        }
                        return sweep(x) < sweep(y) || (sweep(x) == sweep(y) && x < y)
                    }!
                }
                guard pieces[k].1 == pieces[s].0 || polygon.count < 3 else {
                    throw ModelingError("The bevel's roof did not close")
                }
                if polygon.count >= 3 { appendSimpleFaces(polygon, info: info) }
            }
        }
        start = start.map { $0.map { map[$0] } }
        top = top.compactMap { loop in
            var result: [Int] = []
            for p in loop.map({ map[$0] }) where result.last != p { result.append(p) }
            while result.count > 1 && result.first == result.last { result.removeLast() }
            return result.count >= 3 ? result : nil
        }
        creases = creases.map { (map[$0.0], map[$0.1]) }.filter { $0.0 != $0.1 }
        points = points.map { $0 + center }
        try validate()
    }

    private mutating func appendSimpleFaces(_ polygon: [Int], info: (loop: Int, edge: Int, slab: Int)) {
        let m = polygon.count
        var repeated = false
        if m <= 16 {
            outer: for i in 0..<m {
                let vi = polygon[i]
                for j in (i + 1)..<m where polygon[j] == vi { repeated = true; break outer }
            }
        } else {
            var seen: [Int: Int] = [:]
            seen.reserveCapacity(m)
            for (i, v) in polygon.enumerated() where seen.updateValue(i, forKey: v) != nil { repeated = true; break }
        }
        if !repeated {
            faces.append(Face(points: polygon, loop: info.loop, edge: info.edge, slab: info.slab))
            return
        }
        for simple in Self.simpleCycles(polygon) {
            faces.append(Face(points: simple, loop: info.loop, edge: info.edge, slab: info.slab))
        }
    }

    private static func simpleCycles(_ cycle: [Int]) -> [[Int]] {
        var result: [[Int]] = [], pending = [cycle]
        while let cur = pending.popLast() {
            guard cur.count >= 3 else { continue }
            var firstIndex: [Int: Int] = [:], split: (Int, Int)?
            for (i, v) in cur.enumerated() {
                if let prev = firstIndex[v] { split = (prev, i); break }
                firstIndex[v] = i
            }
            if let (i, j) = split {
                pending.append(Array(cur[0..<i] + cur[j...]))
                pending.append(Array(cur[i..<j]))
            } else {
                result.append(cur)
            }
        }
        return result
    }

    /// Check that the roof is closed, single-sided, unfolded, manifold at every vertex, and has properly nested top loops.
    private func validate() throws {
        let n = points.count
        guard n > 0 else { return }
        let areaFloor = -extent * extent * 1e-14
        var directed: [Int: Int] = [:]
        var edges: [(Int, Int)] = []
        directed.reserveCapacity(faces.count * 4)
        edges.reserveCapacity(faces.count * 4)
        for (fi, face) in faces.enumerated() {
            let m = face.points.count
            guard m >= 3 else { throw ModelingError("The bevel's roof did not close") }
            var doubled = 0.0
            for k in 0..<m {
                let a = face.points[k], b = face.points[(k + 1) % m]
                for j in (k + 1)..<m where face.points[j] == a { throw ModelingError("The bevel's roof did not close") }
                if directed.updateValue(fi, forKey: a * n + b) != nil { throw ModelingError("The bevel's roof did not close") }
                edges.append((a, b))
                let pa = points[a] - center, pb = points[b] - center
                doubled += pa.x * pb.y - pa.y * pb.x
            }
            if doubled < areaFloor { throw ModelingError("The bevel's roof folded over") }
        }
        var topShapes: [PlanarLoop] = [], topAreas: [Double] = []
        for (li, loop) in top.enumerated() {
            let m = loop.count
            for k in 0..<m {
                let a = loop[k], b = loop[(k + 1) % m]
                for j in (k + 1)..<m where loop[j] == a { throw ModelingError("The bevel's roof did not close") }
                if directed.updateValue(-10 - li, forKey: a * n + b) != nil { throw ModelingError("The bevel's roof did not close") }
                edges.append((a, b))
            }
            let shape = PlanarLoop(loop.map { points[$0] - center })
            let area = shape.doubledArea
            guard area != 0 else { throw ModelingError("The bevel's roof did not close") }
            topShapes.append(shape)
            topAreas.append(area)
        }
        for (li, loop) in start.enumerated() {
            let m = loop.count
            for k in 0..<m {
                let a = loop[(k + 1) % m], b = loop[k]
                if directed.updateValue(-10000 - li, forKey: a * n + b) != nil { throw ModelingError("The bevel's roof did not close") }
                edges.append((a, b))
            }
        }
        for (a, b) in edges where directed[b * n + a] == nil {
            throw ModelingError("The bevel's roof did not close")
        }
        // Every surviving top hole must sit inside a surviving outer top loop; otherwise an inverted loop survived.
        for i in topShapes.indices where topAreas[i] < 0 {
            let hole = topShapes[i].points, m = hole.count
            let k = (0..<m).max { length2(hole[($0 + 1) % m] - hole[$0]) < length2(hole[($1 + 1) % m] - hole[$1]) }!
            let a = hole[k], b = hole[(k + 1) % m], d = b - a, l = length2(d).squareRoot()
            let probe = (a + b) / 2 + D2(-d.y, d.x) / max(l, 1e-300) * (extent * 1e-9)
            let enclosed = topShapes.indices.contains { j in topAreas[j] > -topAreas[i] && topShapes[j].winding(probe) != 0 }
            if !enclosed { throw ModelingError("The bevel's roof did not close") }
        }
        // Every roof vertex must have a single manifold fan of faces (no bowtie vertices).
        let cornerCount = edges.count
        var head = [Int](repeating: -1, count: n)
        var degree = [Int](repeating: 0, count: n)
        var linkNext = [Int](), entryPrev = [Int](), entryNext = [Int]()
        linkNext.reserveCapacity(cornerCount); entryPrev.reserveCapacity(cornerCount); entryNext.reserveCapacity(cornerCount)
        for face in faces {
            let pts = face.points, m = pts.count
            for k in 0..<m {
                let v = pts[k], idx = linkNext.count
                linkNext.append(head[v]); head[v] = idx; degree[v] += 1
                entryPrev.append(pts[k == 0 ? m - 1 : k - 1])
                entryNext.append(pts[k + 1 == m ? 0 : k + 1])
            }
        }
        for loop in top {
            let m = loop.count
            for k in 0..<m {
                let v = loop[k], idx = linkNext.count
                linkNext.append(head[v]); head[v] = idx; degree[v] += 1
                entryPrev.append(loop[k == 0 ? m - 1 : k - 1])
                entryNext.append(loop[k + 1 == m ? 0 : k + 1])
            }
        }
        var seen = [Bool](repeating: false, count: linkNext.count)
        var stack: [Int] = []
        stack.reserveCapacity(16)
        for v in 0..<n where degree[v] > 1 {
            let first = head[v]
            seen[first] = true
            stack.removeAll(keepingCapacity: true)
            stack.append(first)
            var visited = 1
            while let cur = stack.popLast() {
                let cp = entryPrev[cur], cn = entryNext[cur]
                var e = head[v]
                while e >= 0 {
                    if !seen[e] && (entryPrev[e] == cn || entryNext[e] == cp) {
                        seen[e] = true
                        visited += 1
                        stack.append(e)
                    }
                    e = linkNext[e]
                }
            }
            if visited != degree[v] { throw ModelingError("The bevel's roof did not close") }
        }
    }
}
