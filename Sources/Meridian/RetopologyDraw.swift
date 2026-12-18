import Foundation

extension PolyModifierFields {
    /// Modifier fields of the manual retopology kinds.
    static let retopologyAccepted: [String: Set<CodingKeys>] = [
        "drawFace": [.points, .pixels, .view, .limit], "drawStrip": [.points, .pixels, .view, .limit, .size],
        "extendLoop": [.limit], "fillPatch": [.points], "relaxOnSurface": [],
    ]
}

extension PolyEdit {
    /// Stack kinds for drawing a cage by hand over a retopology target (see `RetopologyTarget`).
    public static let retopologyKinds = ["drawFace", "drawStrip", "extendLoop", "fillPatch", "relaxOnSurface"]

    static let pointsHelp = "object-space points, laid on the target along normal or to the nearest point"
    static let pixelsHelp = "or places [u, v] in a previewAsset picture, 0...1 from the top left, with its view"

    static let retopologyParameters: [String: [String: String]] = [
        "drawFace": ["points": "3 or 4 corners, " + pointsHelp, "pixels": pixelsHelp,
                     "view": "the picture's view, as previewAsset returns it", "normal": "direction to lay points along, such as the view",
                     "limit": "a corner this close to an open vertex joins it, default a quarter of the mean side",
                     "part": "material part of the new face, default its neighbour's"],
        "drawStrip": ["points": "2...4096 points of a line, " + pointsHelp, "pixels": pixelsHelp,
                      "view": "the picture's view", "normal": "direction to lay points along",
                      "amount": "width of the strip in meters", "count": "quads along it, 1...4096",
                      "size": "or the quad length along it, default the width",
                      "limit": "a corner this close to an open vertex joins it, default 0.3 of the smaller quad side"],
        "extendLoop": ["select": "open edges to grow from", "amount": "how far the new row reaches, along the surface",
                       "count": "rows, 1...64, default 1",
                       "limit": "a new vertex this close to another open vertex joins it, default 0.3 of a row"],
        "fillPatch": ["select": "an edge of the open loop to fill", "point": "or a point near the loop",
                      "count": "sides 2...5, default from the loop's corners",
                      "points": "or one point near each corner the patch should keep"],
        "relaxOnSurface": ["select": "vertices to relax, default all", "count": "rounds, 1...1000, default 10",
                           "amount": "step toward the neighbours' mean, 0...1, default 0.5"],
    ]

    static let retopologyModes: [String: [String]] = [:]

    static let retopologyCounts: [String: ClosedRange<Int>] = [
        "drawStrip": 1...4096, "extendLoop": 1...64, "fillPatch": 2...5, "relaxOnSurface": 1...1000,
    ]

    /// Ranges of the fields the retopology kinds add.
    func validateRetopologyFields() throws {
        let e = modifier
        if let points = e.points, !(points.count <= 4096 && points.allSatisfy(PolyBuilder.valid)) {
            throw ModelingError("\(kind) points must be at most 4096 points within ±1000000 meters")
        }
        if let pixels = e.pixels, !(pixels.count <= 4096 && pixels.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 16 && abs($0.y) <= 16 })) {
            throw ModelingError("\(kind) pixels must be at most 4096 places within ±16")
        }
        if e.pixels != nil {
            guard let view = e.view else { throw ModelingError("\(kind) pixels need the view of the picture they were read from") }
            try view.validate()
            guard e.points == nil else { throw ModelingError("\(kind) takes points or pixels, not both") }
        } else if e.view != nil { throw ModelingError("\(kind) view goes with pixels") }
    }

    /// What each retopology kind needs before it can run.
    func validateRetopology() throws {
        let e = modifier, given = e.points?.count ?? e.pixels?.count
        switch kind {
        case "drawFace":
            guard let given, (3...4).contains(given) else { throw ModelingError("drawFace needs 3 or 4 points or pixels") }
        case "drawStrip":
            guard let given, given >= 2 else { throw ModelingError("drawStrip needs at least 2 points or pixels") }
            guard let amount, amount > 0 else { throw ModelingError("drawStrip needs a width, amount above 0") }
            if e.size != nil, count != nil { throw ModelingError("drawStrip takes count or size, not both") }
        case "extendLoop":
            guard select != nil else { throw ModelingError("extendLoop needs the open edges to grow from") }
            guard let amount, amount > 0 else { throw ModelingError("extendLoop needs a distance, amount above 0") }
        case "fillPatch":
            if let points = e.points, !(2...5).contains(points.count) { throw ModelingError("fillPatch takes 2...5 corner points") }
            if e.points != nil, count != nil, e.points!.count != count { throw ModelingError("fillPatch count must match its corner points") }
        case "relaxOnSurface":
            if let amount, !(0...1).contains(amount) { throw ModelingError("relaxOnSurface amount must be within 0...1") }
        default: break
        }
        if let limit = e.limit, !(limit.isFinite && limit >= 0 && limit <= 1e6) {
            throw ModelingError("\(kind) limit must be within 0...1000000 meters")
        }
    }
}

extension PolyMesh {
    /// Run a retopology kind.
    func retopologyEdit(_ edit: PolyEdit, _ picked: PolySelection, inputs: PolyModifierInputs) throws -> PolyMesh {
        let surface = try inputs.retopologySurface()
        switch edit.kind {
        case "drawFace": return try drawingFace(edit, surface: surface)
        case "drawStrip": return try drawingStrip(edit, surface: surface)
        case "extendLoop": return try extendingLoop(converting(picked, to: .edge).mask, edit, surface: surface)
        case "fillPatch": return try fillingPatch(edit.select == nil ? nil : converting(picked, to: .edge).mask, edit, surface: surface)
        case "relaxOnSurface": return try relaxedOnSurface(converting(picked, to: .vertex).mask, edit, surface: surface)
        default: throw ModelingError("Unknown edit: \(edit.kind)")
        }
    }

    /// The edit's points laid on the target: pixels along their rays from the picture's eye, points along
    /// `normal` or to the nearest point. Without a target, points stay where they are.
    func drawnPoints(_ edit: PolyEdit, surface: RetopologySurface?) throws -> [V3] {
        if let pixels = edit.modifier.pixels, let view = edit.modifier.view {
            guard let surface else { throw ModelingError("\(edit.kind) pixels need a retopology target to land on") }
            return try pixels.enumerated().map { i, uv in
                let ray = view.ray(through: uv)
                guard let hit = surface.seen(from: ray.origin, direction: ray.direction) else {
                    throw ModelingError("\(edit.kind) pixel \(i) at [\(uv.x), \(uv.y)] does not meet the target")
                }
                return hit.position
            }
        }
        let points = edit.modifier.points ?? []
        guard let surface else { return points }
        return points.map { surface.place($0, direction: edit.normal) }
    }

    /// Vertices a drawn corner may join: open vertices and vertices no face uses yet.
    public func openVertices() -> [Int] { (0..<vertexCount).filter { vertexCorners[$0] < 0 || isBoundary(vertex: $0) } }

    /// The open vertex nearest `p` within `limit`, not yet taken; ties go to the lower number.
    func joinable(_ p: V3, among open: [Int], limit: Float, taken: Set<Int>) -> Int? {
        var best: (Int, Float)?
        for v in open where !taken.contains(v) {
            let d = length(positions[v] - p)
            if d <= limit, best.map({ d < $0.1 }) != false { best = (v, d) }
        }
        return best?.0
    }

    /// Which way new faces must wind: reversed when one of them runs along an existing edge in that
    /// edge's own direction, kept when against it, and nil when they share no edge with the mesh.
    func windingAgainst(_ faces: [[Int]]) throws -> Bool? {
        var verdict: Bool?
        for face in faces {
            for k in face.indices {
                let a = face[k], b = face[(k + 1) % face.count]
                guard a < vertexCount, b < vertexCount else { continue }
                let same = outgoing(a).contains { target($0) == b }, opposite = outgoing(b).contains { target($0) == a }
                // An edge with faces on both sides cannot take another; building says so.
                guard same != opposite else { continue }
                if verdict == !same { throw ModelingError("The new faces would meet the mesh with both windings") }
                verdict = same
            }
        }
        return verdict
    }

    /// The part of the face across an existing edge the new face runs along, else 0.
    func neighbourPart(_ face: [Int]) -> Int {
        for k in face.indices {
            let a = face[k], b = face[(k + 1) % face.count]
            guard a < vertexCount, b < vertexCount else { continue }
            if let h = outgoing(a).first(where: { target($0) == b || corners[prev($0)] == b }) { return parts[cornerFaces[h]] }
        }
        return 0
    }

    /// One quad or triangle through three or four points on the target, joining open vertices it lands near.
    func drawingFace(_ edit: PolyEdit, surface: RetopologySurface?) throws -> PolyMesh {
        let points = try drawnPoints(edit, surface: surface), n = points.count
        let sides = (0..<n).map { length(points[($0 + 1) % n] - points[$0]) }
        guard sides.min()! > 1e-7 * max(1, sides.max()!) else { throw ModelingError("drawFace corners must be apart") }
        let limit = edit.modifier.limit ?? 0.25 * sides.reduce(0, +) / Float(n)
        let open = openVertices()
        var builder = PolyBuilder(self, faces: true), face: [Int] = [], taken = Set<Int>()
        for p in points {
            if let v = joinable(p, among: open, limit: limit, taken: taken) {
                face.append(v)
                taken.insert(v)
            } else { face.append(builder.vertex(p)) }
        }
        try orient(&face, builder.positions, surface: surface, view: edit.normal)
        builder.face(face, [V2](repeating: .zero, count: n), part: edit.part ?? neighbourPart(face))
        return try built(builder, edit.kind)
    }

    /// Turn new faces to agree with the mesh where they touch it, else to face out of the target, else toward the eye.
    func orient(_ face: inout [Int], _ positions: [V3], surface: RetopologySurface?, view: V3?) throws {
        if let against = try windingAgainst([face]) {
            if against { face.reverse() }
            return
        }
        var normal = V3.zero, center = V3.zero
        for k in face.indices {
            normal += cross(positions[face[k]], positions[face[(k + 1) % face.count]])
            center += positions[face[k]]
        }
        center /= Float(face.count)
        if let surface {
            if dot(normal, surface.nearest(center).normal) < 0 { face.reverse() }
        } else if let view, dot(normal, view) > 0 { face.reverse() }
    }

    /// Build new faces into the cage. A corner that joins the cage only at a vertex, with no edge in
    /// common, would pinch two fans of faces together; it gets its own vertex at the same place, and
    /// copies are joined again as soon as faces drawn between them make the join manifold.
    func built(_ builder: PolyBuilder, _ kind: String) throws -> PolyMesh {
        do { return try builder.build(keepingUnused: true, splittingFans: true).weldingTouchingCopies() }
        catch { throw ModelingError("\(kind) cannot join the mesh there: \(error)") }
    }

    /// Used vertices at exactly the same place joined into the lowest of them wherever the mesh stays
    /// manifold, and the vertices joined away dropped.
    func weldingTouchingCopies() throws -> PolyMesh {
        var first: [PositionKey: Int] = [:], index: [Int: Int] = [:], groups: [[Int]] = []
        for v in 0..<vertexCount where vertexCorners[v] >= 0 {
            let key = PositionKey(positions[v])
            guard let root = first[key] else { first[key] = v; continue }
            if let g = index[root] { groups[g].append(v) } else { index[root] = groups.count; groups.append([root, v]) }
        }
        guard !groups.isEmpty else { return self }
        func joining(_ chosen: [[Int]], in mesh: PolyMesh) -> PolyMesh? {
            var root: [Int: Int] = [:]
            for group in chosen { for v in group.dropFirst() { root[v] = group[0] } }
            func moved(_ v: Int) -> Int { root[v] ?? v }
            var builder = PolyBuilder(mesh, faces: true)
            builder.corners = builder.corners.map(moved)
            var flags: [EdgeKey: EdgeFlags] = [:]
            for key in builder.flags.keys.sorted(by: { ($0.a, $0.b) < ($1.a, $1.b) }) { flags[EdgeKey(moved(key.a), moved(key.b))] = builder.flags[key] }
            builder.flags = flags
            return try? builder.build(keepingUnused: true)
        }
        // Copies often close together (two corners of one new face), so all at once first, then one by one.
        if let joined = joining(groups, in: self) { return try PolyBuilder(joined, faces: true).build() }
        var mesh = self, merged = false
        for group in groups {
            guard let joined = joining([group], in: mesh) else { continue }
            mesh = joined
            merged = true
        }
        return merged ? try PolyBuilder(mesh, faces: true).build() : mesh
    }

    /// A row of quads along a line on the target, `amount` wide.
    func drawingStrip(_ edit: PolyEdit, surface: RetopologySurface?) throws -> PolyMesh {
        let width = edit.amount!
        let marks = try drawnPoints(edit, surface: surface)
        // The line, cut finely and laid on the surface so its length is measured along it: each piece
        // goes along the normal blended between its marks, so a chord deep under a curved target lands straight above.
        let ups = marks.map { surface?.nearest($0).normal ?? .zero }
        var line = [marks[0]]
        for i in 1..<marks.count {
            let pieces = max(1, min(256, Int((length(marks[i] - marks[i - 1]) / (width * 0.25)).rounded(.up))))
            for k in 1...pieces {
                let t = Float(k) / Float(pieces), q = mix(marks[i - 1], marks[i], t)
                guard let surface, k < pieces else { line.append(q); continue }
                let blend = edit.normal ?? mix(ups[i - 1], ups[i], t)
                line.append(length(blend) > 1e-6 ? surface.projected(q, along: normalized(blend)).position : surface.nearest(q).position)
            }
        }
        var lengths = [Float(0)]
        for i in 1..<line.count { lengths.append(lengths[i - 1] + length(line[i] - line[i - 1])) }
        let total = lengths.last!
        guard total > width * 1e-3 else { throw ModelingError("drawStrip line is too short for its width") }
        let count = edit.count ?? max(1, min(4096, Int((total / (edit.modifier.size ?? width)).rounded())))
        func at(_ s: Float) -> V3 {
            var i = 1
            while i < lengths.count - 1 && lengths[i] < s { i += 1 }
            let span = lengths[i] - lengths[i - 1]
            return mix(line[i - 1], line[i], span > 0 ? (s - lengths[i - 1]) / span : 0)
        }
        let stations = (0...count).map { k -> V3 in
            let p = at(total * Float(k) / Float(count))
            return surface?.nearest(p).position ?? p
        }
        let fallback = edit.normal.map { -normalized($0) } ?? V3(0, 1, 0)
        var rails: [(V3, V3)] = []
        for k in 0...count {
            let tangent = normalized(stations[min(count, k + 1)] - stations[max(0, k - 1)])
            let up = surface?.nearest(stations[k]).normal ?? fallback
            var across = cross(tangent, up)
            if length(across) < 1e-6 { across = cross(tangent, abs(tangent.y) < 0.9 ? V3(0, 1, 0) : V3(1, 0, 0)) }
            across = normalized(across) * (width / 2)
            let a = stations[k] + across, b = stations[k] - across
            rails.append((surface?.place(a, direction: nil) ?? a, surface?.place(b, direction: nil) ?? b))
        }
        let limit = edit.modifier.limit ?? 0.3 * min(width, total / Float(count))
        let open = openVertices()
        var builder = PolyBuilder(self, faces: true), taken = Set<Int>(), ids: [(Int, Int)] = []
        func vertex(_ p: V3) -> Int {
            if let v = joinable(p, among: open, limit: limit, taken: taken) {
                taken.insert(v)
                return v
            }
            return builder.vertex(p)
        }
        for (a, b) in rails { ids.append((vertex(a), vertex(b))) }
        var faces = (0..<count).map { k in [ids[k].0, ids[k + 1].0, ids[k + 1].1, ids[k].1] }
        for (k, face) in faces.enumerated() where Set(face).count < 4 {
            throw ModelingError("drawStrip quad \(k) joins one vertex twice; draw it wider or with a smaller limit")
        }
        let reverse: Bool
        if let against = try windingAgainst(faces) { reverse = against }
        else {
            // Most quads facing away from the target decide it.
            var away = 0
            for face in faces {
                let p = face.map { builder.positions[$0] }
                let n = cross(p[2] - p[0], p[3] - p[1]), c = (p[0] + p[1] + p[2] + p[3]) / 4
                let up = surface?.nearest(c).normal ?? fallback
                if dot(n, up) < 0 { away += 1 }
            }
            reverse = away * 2 > faces.count
        }
        if reverse { faces = faces.map { Array($0.reversed()) } }
        let part = edit.part ?? faces.lazy.map(neighbourPart).first { $0 != 0 } ?? 0
        for face in faces { builder.face(face, [V2](repeating: .zero, count: 4), part: part) }
        return try built(builder, edit.kind)
    }

    /// Grow `count` rows of quads outward from runs of selected open edges, each reaching `amount / count`
    /// along the surface, square to the border.
    func extendingLoop(_ chosen: [Bool], _ edit: PolyEdit, surface: RetopologySurface?) throws -> PolyMesh {
        var runs: [(edges: [Int], closed: Bool)] = []
        for loop in boundaryLoops() {
            let picked = loop.map { chosen[edges[$0]] }
            if picked.allSatisfy({ $0 }) { runs.append((loop, true)); continue }
            guard let gap = picked.firstIndex(of: false) else { continue }
            var run: [Int] = []
            for k in 1...loop.count {
                let i = (gap + k) % loop.count
                if picked[i] { run.append(loop[i]) } else if !run.isEmpty { runs.append((run, false)); run = [] }
            }
            if !run.isEmpty { runs.append((run, false)) }
        }
        guard !runs.isEmpty else { throw ModelingError("extendLoop needs selected open edges") }
        let rows = edit.count ?? 1, step = edit.amount! / Float(rows)
        let limit = edit.modifier.limit ?? 0.3 * step
        var builder = PolyBuilder(self, faces: true)
        let open = openVertices()
        var taken = Set<Int>()
        for run in runs {
            // The chain of vertices and, per edge, the face it borders.
            var chain = run.edges.map { corners[$0] }
            if !run.closed { chain.append(target(run.edges.last!)) }
            var normals = run.edges.map { faceNormal(cornerFaces[$0]) }
            let part = parts[cornerFaces[run.edges[0]]]
            let inChain = Set(chain)
            for _ in 0..<rows {
                let p = chain.map { builder.positions[$0] }
                let count = run.closed ? chain.count : chain.count - 1
                var outs: [V3] = []
                for e in 0..<count {
                    let d = p[(e + 1) % chain.count] - p[e]
                    let up = surface?.nearest((p[e] + p[(e + 1) % chain.count]) / 2).normal ?? normals[e]
                    outs.append(normalized(cross(d, up)))
                }
                var next: [Int] = []
                for v in chain.indices {
                    let before = run.closed ? (v + count - 1) % count : v - 1, after = v < count ? v : -1
                    let around = [before, after].filter { $0 >= 0 && $0 < count }.map { outs[$0] }
                    var direction = normalized(around.reduce(.zero, +))
                    if direction == .zero { direction = around[0] }
                    // Keep the row's width where the border turns.
                    let miter = around.map { dot(direction, $0) }.min() ?? 1
                    var q = p[v], reach = step / max(0.5, miter)
                    let pieces = 4
                    for _ in 0..<pieces {
                        q += direction * (reach / Float(pieces))
                        if let surface {
                            let landed = surface.nearest(q)
                            q = landed.position
                            direction = normalized(direction - landed.normal * dot(direction, landed.normal))
                        }
                    }
                    if let surface, let axis = surface.axis, p[v][axis] == 0 { q = surface.centred(q) }
                    let joined = joinable(q, among: open.filter { !inChain.contains($0) }, limit: limit, taken: taken)
                    if let joined { taken.insert(joined) }
                    next.append(joined ?? builder.vertex(q))
                }
                for e in 0..<count {
                    let a = chain[e], b = chain[(e + 1) % chain.count], c = next[e], d = next[(e + 1) % chain.count]
                    guard Set([a, b, c, d]).count == 4 else { throw ModelingError("extendLoop row folds onto itself; use a shorter amount") }
                    builder.face([b, a, c, d], [V2](repeating: .zero, count: 4), part: part)
                }
                normals = (0..<count).map { e in
                    let a = builder.positions[chain[e]], b = builder.positions[chain[(e + 1) % chain.count]]
                    let c = builder.positions[next[e]], d = builder.positions[next[(e + 1) % chain.count]]
                    return normalized(cross(a - d, c - b))
                }
                chain = next
            }
        }
        return try built(builder, edit.kind)
    }

    /// Even out spacing: each free vertex steps toward its neighbours' mean within the target's tangent
    /// plane and lands back on the surface. Open borders, vertices on sharp or creased edges and
    /// unselected vertices stay; vertices on the mirror plane move along it. Without a target the
    /// cage's own vertex normals give the tangent planes.
    func relaxedOnSurface(_ chosen: [Bool], _ edit: PolyEdit, surface: RetopologySurface?) throws -> PolyMesh {
        var held = (0..<vertexCount).map { !chosen[$0] || vertexCorners[$0] < 0 || isBoundary(vertex: $0) }
        for e in 0..<edgeCount where sharp[e] || creases[e] > 0 {
            let (a, b) = edgeVertices(e)
            held[a] = true
            held[b] = true
        }
        let rounds = edit.count ?? 10, amount = edit.amount ?? 0.5
        let rings = (0..<vertexCount).map { held[$0] ? [] : neighbors($0) }
        let normals = surface == nil ? (0..<vertexCount).map(vertexNormal) : []
        var p = positions
        for _ in 0..<rounds {
            var next = p
            for v in 0..<vertexCount where !held[v] && !rings[v].isEmpty {
                let mean = rings[v].reduce(V3.zero) { $0 + p[$1] } / Float(rings[v].count)
                let up = surface?.nearest(p[v]).normal ?? normals[v]
                var step = (mean - p[v]) * amount
                step -= up * dot(step, up)
                guard let surface else { next[v] = p[v] + step; continue }
                var q = surface.nearest(p[v] + step).position
                if let axis = surface.axis, p[v][axis] == 0 { q = surface.centred(q) }
                next[v] = q
            }
            p = next
        }
        return try moving(p)
    }
}
