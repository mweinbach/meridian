import Foundation

/// The roof over a planar area: its outline moved inward at unit speed, each
/// edge along its own normal, as a straight skeleton moves it (Aichholzer and
/// Aurenhammer 1995). Events are taken in time order (Felkel and Obdržálek 1998):
/// an edge event drops an edge that has shrunk to nothing and joins its
/// neighbours; a split event cuts the outline where a reflex corner reaches an
/// edge across a thin part, and the same event joins a hole to its outline when
/// the two meet; a loop that has closed to a line ends there as a ridge.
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
        /// 0 edge event of edge a→b; 1 reflex vertex a reaching edge b→c.
        var kind: Int
        var a, b, c: Int
        var order: Int
        static func < (l: Event, r: Event) -> Bool {
            if l.time != r.time { return l.time < r.time }
            if l.kind != r.kind { return l.kind < r.kind }
            return l.order < r.order
        }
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
    private var center = D2(0, 0)
    /// Distances below this are taken as zero.
    private var tolerance = 0.0
    /// Points this close count as meeting.
    private var near = 0.0
    private var limit = 0.0

    /// Build the roof of `area` up to the last of `levels` (rising insets, the first above 0).
    init(_ area: PlanarArea, levels: [Double]) throws {
        var low = D2(repeating: .infinity), high = D2(repeating: -.infinity)
        for loop in area.loops { for p in loop.points { low = pointwiseMin(low, p); high = pointwiseMax(high, p) } }
        let extent = max(high.x - low.x, high.y - low.y, levels.last ?? 0, 1e-12)
        let tolerance = extent * 1e-11
        loops = area.loops.compactMap { Self.cleaned($0, tolerance: tolerance) }
        self.tolerance = tolerance
        near = extent * 1e-8
        center = (low + high) / 2
        limit = (levels.last ?? 0) + tolerance
        try run(levels: levels)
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
        let budget = 64 * movers.count + 4096
        for (k, level) in levels.enumerated() {
            while let event = queue.first, event.time <= level + tolerance {
                _ = queue.pop()
                guard current(event) else { continue }
                handled += 1
                guard handled <= budget else { throw ModelingError("The bevel's inset did not settle") }
                try handle(event, time: min(max(event.time, 0), level))
            }
            let isLast = k == levels.count - 1
            closeFaces(at: level)
            if isLast { collectTop() } else { openFaces(slab: k + 1) }
        }
        try finish()
    }

    private mutating func addPoint(_ p: D2, _ t: Double) -> Int {
        points.append(p)
        times.append(t)
        alias.append(points.count - 1)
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
        let length = ((position(w, now) - position(v, now)) * d).sum()
        let rate = ((movers[w].velocity - movers[v].velocity) * d).sum()
        var time: Double?
        if rate < -1e-12 { time = now + max(length, 0) / -rate }
        else if length <= tolerance { time = now }
        if collapsesNow(v, w, at: now) { time = now }
        guard let time, time <= limit else { return }
        push(time, 0, v, w, -1)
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
        guard a != v, b != v, movers[v].alive, movers[a].alive else { return nil }
        let line = movers[a].outLine, normal = lineNormal[line], d = lineDirection[line]
        // A vertex already stands on its own two lines.
        guard line != movers[v].inLine, line != movers[v].outLine else { return nil }
        let p = position(v, now)
        let gap = (normal * p).sum() - lineOffset[line] - now
        let closing = 1 - (normal * movers[v].velocity).sum()
        guard gap >= -tolerance, closing > 1e-12 else { return nil }
        let time = now + max(gap, 0) / closing
        guard time <= limit else { return nil }
        let h = position(v, time), pa = position(a, time), pb = position(b, time)
        let length = ((pb - pa) * d).sum(), along = ((h - pa) * d).sum()
        guard length >= -tolerance, along >= -tolerance, along <= length + tolerance else { return nil }
        // Reaching an end of the edge is meeting that vertex; `vertexEvent` tells a true meeting from two corners
        // that already move apart.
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
        if e.kind == 0 { return movers[e.a].next == e.b }
        return movers[e.c].alive && movers[e.b].next == e.c && e.b != e.a && e.c != e.a
    }

    private mutating func handle(_ e: Event, time t: Double) throws {
        if e.kind == 0 { try edgeEvent(e.a, e.b, t) } else { try splitEvent(e.a, e.b, e.c, t) }
    }

    // MARK: Roof faces

    /// The roof point of `v` at time `t`: a new point on its path, or its last one when it started then.
    private mutating func advance(_ v: Int, to t: Double) -> Int {
        if t - movers[v].start <= tolerance { return movers[v].point }
        let p = position(v, t), id = addPoint(p, t)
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
        if movers[v].point == id { return }
        if length2(points[movers[v].point] - points[id]) <= near * near { join(movers[v].point, id) } else { trace(v, movers[v].point, id) }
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
        for v in movers.indices where movers[v].alive { _ = advance(v, to: level) }
        for v in movers.indices where movers[v].alive {
            segments[movers[v].outFace].append((movers[movers[v].next].point, movers[v].point))
        }
    }

    private mutating func collectTop() {
        var seen = Set<Int>()
        for v in movers.indices where movers[v].alive && !seen.contains(v) {
            var loop: [Int] = [], k = v
            repeat {
                seen.insert(k)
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

    private mutating func edgeEvent(_ v: Int, _ w: Int, _ t: Double) throws {
        let before = movers[v].prev, after = movers[w].next
        if before == w {
            // Two vertices with two edges between them: a line that ends here.
            vanish(v, at: t)
            return
        }
        let id: Int
        // An edge collapsing onto a ridge ends where its other vertex is: the ridge runs along the edge.
        if movers[w].ridge && !movers[v].ridge { id = advance(v, to: t) }
        else if movers[v].ridge && !movers[w].ridge { id = advance(w, to: t) }
        else if t - movers[v].start <= tolerance { id = movers[v].point }
        else if t - movers[w].start <= tolerance { id = movers[w].point }
        else { id = addPoint((position(v, t) + position(w, t)) / 2, t) }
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

    private mutating func splitEvent(_ v: Int, _ a: Int, _ b: Int, _ t: Double) throws {
        // Reaching the edge at one of its ends is meeting that vertex.
        let h = position(v, t)
        for q in [a, b] where length2(position(q, t) - h) <= near * near {
            if q == movers[v].next { return try edgeEvent(v, q, t) }
            if q == movers[v].prev { return try edgeEvent(q, v, t) }
            return vertexEvent(v, q, t)
        }
        let id = advance(v, to: t)
        let before = movers[v].prev, after = movers[v].next
        narrowed(t)
        // va continues the reached edge into v's outgoing edge; vb comes in on v's incoming edge and continues the reached edge.
        let va = newMover(at: id, time: t, inLine: movers[a].outLine, outLine: movers[v].outLine, outFace: movers[v].outFace,
                          sharpFrom: false)
        let vb = newMover(at: id, time: t, inLine: movers[v].inLine, outLine: movers[a].outLine, outFace: movers[a].outFace,
                          sharpFrom: false)
        movers[v].alive = false
        link(a, va)
        link(va, after)
        link(before, vb)
        link(vb, b)
        settle([va, vb], at: t)
    }

    /// Reflex vertex `v` meets vertex `q` head on: the outline pinches there into two corners,
    /// one joining q's incoming edge to v's outgoing edge and one joining v's incoming edge to q's outgoing edge.
    private mutating func vertexEvent(_ v: Int, _ q: Int, _ t: Double) {
        // A true meeting has the two empty wedges side by side: going anticlockwise from v's incoming edge,
        // v's outgoing edge, then q's incoming edge, then q's outgoing edge. Otherwise the two corners are
        // already moving apart, and reconnecting them would only undo itself.
        let rays = [-lineDirection[movers[v].inLine], lineDirection[movers[v].outLine],
                    -lineDirection[movers[q].inLine], lineDirection[movers[q].outLine]]
        let turns = rays.dropFirst().map { r -> Double in
            let a = rays[0], angle = atan2(a.x * r.y - a.y * r.x, (a * r).sum())
            return angle <= 1e-12 ? angle + 2 * .pi : angle
        }
        guard turns[0] <= turns[1] + 1e-9, turns[1] <= turns[2] + 1e-9 else { return }
        let id = advance(v, to: t)
        land(q, on: id, at: t)
        narrowed(t)
        let vBefore = movers[v].prev, vAfter = movers[v].next, qBefore = movers[q].prev, qAfter = movers[q].next
        let p1 = newMover(at: id, time: t, inLine: movers[q].inLine, outLine: movers[v].outLine, outFace: movers[v].outFace, sharpFrom: false)
        let p2 = newMover(at: id, time: t, inLine: movers[v].inLine, outLine: movers[q].outLine, outFace: movers[q].outFace, sharpFrom: false)
        movers[v].alive = false
        movers[q].alive = false
        link(qBefore, p1)
        link(p1, vAfter)
        link(vBefore, p2)
        link(p2, qAfter)
        settle([p1, p2], at: t)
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
        // Events at one moment and place can each make a point there: weld them, so faces share their corners.
        let order = points.indices.sorted { points[$0].x != points[$1].x ? points[$0].x < points[$1].x : $0 < $1 }
        for (k, i) in order.enumerated() {
            var j = k + 1
            while j < order.count && points[order[j]].x - points[i].x <= near {
                let other = order[j]
                if length2(points[other] - points[i]) <= near * near && abs(times[other] - times[i]) <= near { join(i, other) }
                j += 1
            }
        }
        let map = alias.indices.map { root($0) }
        for (f, list) in segments.enumerated() {
            var outgoing: [Int: [Int]] = [:], pieces: [(Int, Int)] = []
            for (a, b) in list {
                let ra = map[a], rb = map[b]
                guard ra != rb else { continue }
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
                    // Where the face touches itself, keep to the same lobe: the first edge clockwise from the way back.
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
                if polygon.count >= 3 {
                    faces.append(Face(points: polygon, loop: faceInfo[f].loop, edge: faceInfo[f].edge, slab: faceInfo[f].slab))
                }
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
    }
}
