import Foundation

extension PolyModifierFields {
    /// Modifier fields of the manual retopology kinds.
    static let retopologyAccepted: [String: Set<CodingKeys>] = [
        "drawFace": [.points, .pixels, .uv, .imagePixels, .view, .sheet, .picture, .limit],
        "drawStrip": [.points, .pixels, .uv, .imagePixels, .view, .sheet, .picture, .limit, .size],
        "extendLoop": [.limit], "fillPatch": [.points], "relaxOnSurface": [],
    ]
}

extension PolyEdit {
    /// Stack kinds for drawing a cage by hand over a retopology target (see `RetopologyTarget`).
    public static let retopologyKinds = ["drawFace", "drawStrip", "extendLoop", "fillPatch", "relaxOnSurface"]

    static let pointsHelp = "object-space points, laid on the target along normal or to the nearest point"
    static let pixelsHelp = "normalized [u, v] in 0...1 with view, or whole-image [x, y] pixels with sheet"
    static let uvHelp = "explicit normalized [u, v] in 0...1 of the picture, with view or sheet + picture"
    static let imagePixelsHelp = "explicit image pixels [x, y] (whole-image pixels with sheet, or view pixels with view)"

    static let retopologyParameters: [String: [String: String]] = [
        "drawFace": ["points": "3 or 4 corners, " + pointsHelp, "pixels": pixelsHelp, "uv": uvHelp, "imagePixels": imagePixelsHelp,
                     "view": "the picture's view, as previewAsset returns it",
                     "sheet": "pictures array of a previewAsset contact sheet",
                     "picture": "picture name inside sheet",
                     "normal": "direction to lay points along, such as the view",
                     "limit": "a corner this close to an open vertex joins it, default a quarter of the mean side",
                     "part": "material part of the new face, default its neighbour's"],
        "drawStrip": ["points": "2...4096 points of a line, " + pointsHelp, "pixels": pixelsHelp, "uv": uvHelp, "imagePixels": imagePixelsHelp,
                      "view": "the picture's view", "sheet": "pictures array of a previewAsset contact sheet",
                      "picture": "picture name inside sheet", "normal": "direction to lay points along",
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

    /// Resolve picture coordinates (`uv`, `imagePixels` or `pixels`) of a drawing edit into
    /// normalized `[u, v]` in `0...1` and the picture's `InspectionView`.
    func resolvedPicturePoints() throws -> (uvs: [V2], view: InspectionView)? {
        let e = modifier
        let hasPicture = e.pixels != nil || e.uv != nil || e.imagePixels != nil
        guard hasPicture else { return nil }
        guard !(e.view != nil && e.sheet != nil) else {
            throw ModelingError("\(kind) takes view or sheet, not both")
        }
        if let sheet = e.sheet {
            let chosen: PreviewPicture
            if let uv = e.uv {
                guard !uv.isEmpty else { throw ModelingError("\(kind) uv must not be empty") }
                chosen = try PreviewPicture.resolve(in: sheet, named: e.picture, at: kind)
                try chosen.view.validate()
                return (uv, chosen.view)
            }
            let raw = e.imagePixels ?? e.pixels!
            guard let first = raw.first else { throw ModelingError("\(kind) pixels must not be empty") }
            chosen = try PreviewPicture.resolve(in: sheet, named: e.picture, containing: first, at: kind)
            try chosen.view.validate()
            return (raw.map { chosen.place(ofPixel: $0) }, chosen.view)
        }
        guard e.picture == nil else { throw ModelingError("\(kind) picture goes with sheet") }
        guard let view = e.view else { throw ModelingError("\(kind) picture coordinates need view or sheet") }
        try view.validate()
        if let uv = e.uv { return (uv, view) }
        if let imagePixels = e.imagePixels { return (imagePixels.map { view.place(ofPixel: $0) }, view) }
        return (e.pixels!, view)
    }

    /// Ranges of the fields the retopology kinds add.
    func validateRetopologyFields() throws {
        let e = modifier
        if let points = e.points, !(points.count <= 4096 && points.allSatisfy(PolyBuilder.valid)) {
            throw ModelingError("\(kind) points must be at most 4096 points within ±1000000 meters")
        }
        let forms = (e.points != nil ? 1 : 0) + (e.pixels != nil ? 1 : 0) + (e.uv != nil ? 1 : 0) + (e.imagePixels != nil ? 1 : 0)
        if e.pixels != nil || e.uv != nil || e.imagePixels != nil {
            guard e.view != nil || e.sheet != nil else {
                if e.pixels != nil {
                    throw ModelingError("\(kind) pixels need the view of the picture they were read from (or sheet); accepted forms: \(BrushPath.acceptedForms)")
                }
                throw ModelingError("\(kind) picture coordinates need view or sheet; accepted forms: \(BrushPath.acceptedForms)")
            }
        } else if e.view != nil || e.sheet != nil || e.picture != nil {
            throw ModelingError("\(kind) view, sheet and picture go with uv, imagePixels or pixels")
        }
        if forms > 1 {
            throw ModelingError("\(kind) takes exactly one of: \(BrushPath.acceptedForms)")
        }
        if let uv = e.uv, !(uv.count <= 4096 && uv.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 16 && abs($0.y) <= 16 })) {
            throw ModelingError("\(kind) uv must be at most 4096 places within ±16 (0...1 inside the picture)")
        }
        if let imagePixels = e.imagePixels, !(imagePixels.count <= 4096 && imagePixels.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 131_072 && abs($0.y) <= 131_072 })) {
            throw ModelingError("\(kind) imagePixels must be at most 4096 finite pixel coordinates within ±131072")
        }
        if let pixels = e.pixels {
            if e.sheet != nil {
                guard pixels.count <= 4096 && pixels.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 131_072 && abs($0.y) <= 131_072 }) else {
                    throw ModelingError("\(kind) pixels with sheet must be at most 4096 finite pixel coordinates within ±131072")
                }
            } else if !(pixels.count <= 4096 && pixels.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 16 && abs($0.y) <= 16 })) {
                throw ModelingError("\(kind) pixels with view must be at most 4096 normalized [u, v] places within ±16; for image pixels [x, y] pass imagePixels (or pixels with sheet), and for normalized coordinates pass uv")
            }
        }
        if e.pixels != nil || e.uv != nil || e.imagePixels != nil {
            let rawCount = e.uv?.count ?? e.imagePixels?.count ?? e.pixels?.count ?? 0
            if rawCount > 0 { _ = try resolvedPicturePoints() }
        }
    }

    /// What each retopology kind needs before it can run.
    func validateRetopology() throws {
        let e = modifier, given = e.points?.count ?? e.uv?.count ?? e.imagePixels?.count ?? e.pixels?.count
        switch kind {
        case "drawFace":
            guard let given, (3...4).contains(given) else {
                throw ModelingError("drawFace needs 3 or 4 points, uv, imagePixels or pixels (\(BrushPath.acceptedForms))")
            }
        case "drawStrip":
            guard let given, given >= 2 else {
                throw ModelingError("drawStrip needs at least 2 points, uv, imagePixels or pixels (\(BrushPath.acceptedForms))")
            }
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
        if let (uvs, view) = try edit.resolvedPicturePoints() {
            guard let surface else { throw ModelingError("\(edit.kind) picture coordinates need a retopology target to land on") }
            return try uvs.enumerated().map { i, uv in
                let ray = view.ray(through: uv)
                guard let hit = surface.seen(from: ray.origin, direction: ray.direction) else {
                    throw ModelingError("\(edit.kind) point \(i) at [\(uv.x), \(uv.y)] does not meet the target")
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
    func joinable(_ p: V3, among open: [Int], limit: Float, taken: Set<Int>, in points: [V3]? = nil) -> Int? {
        let pts = points ?? positions
        var best: (Int, Float)?
        for v in open where !taken.contains(v) {
            let d = length(pts[v] - p)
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
        let metrics = retopoFaceMetrics(face, builder.positions)
        let faceUp: D3
        if let surface {
            faceUp = D3(surface.nearest(V3(metrics.center)).normal)
        } else if let view = edit.normal {
            faceUp = -D3(normalized(view))
        } else {
            faceUp = metrics.twiceArea
        }
        if retopoFaceFolded(face, builder.positions, up: faceUp) {
            throw ModelingError("drawFace would fold against the surface; place corners in order without crossing an existing edge or use a smaller limit")
        }
        if surface == nil && edit.normal == nil {
            let fn = normalized(V3(metrics.twiceArea))
            for k in face.indices {
                let a = face[k], b = face[(k + 1) % face.count]
                guard a < vertexCount, b < vertexCount else { continue }
                if let h = outgoing(b).first(where: { target($0) == a }), dot(fn, faceNormal(cornerFaces[h])) < -0.5 {
                    throw ModelingError("drawFace would fold back over an adjacent face")
                }
            }
        }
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
        var prevNormal: V3?
        var stripBoxes: [(face: [Int], up: D3, box: RetopoBox)] = []
        stripBoxes.reserveCapacity(faces.count)
        let checkAllPairs = faces.count <= 512
        for (k, face) in faces.enumerated() {
            let metrics = retopoFaceMetrics(face, builder.positions)
            let up = surface.map { D3($0.nearest(V3(metrics.center)).normal) }
                ?? (edit.normal.map { -D3(normalized($0)) } ?? metrics.twiceArea)
            if retopoFaceFolded(face, builder.positions, up: up) {
                throw ModelingError("drawStrip quad \(k) would fold; draw a gentler curve, use a narrower amount or a smaller limit")
            }
            let fn = normalized(V3(metrics.twiceArea))
            if surface == nil, let prev = prevNormal, dot(fn, prev) < -0.5 {
                throw ModelingError("drawStrip quad \(k) would fold back over the previous quad; draw a gentler curve")
            }
            let box = RetopoBox(face, builder.positions)
            let firstCheck = checkAllPairs ? 0 : max(0, k - 1)
            for j in firstCheck..<k where box.overlaps(stripBoxes[j].box) {
                if retopoQuadsOverlapOnSurface(face, up0: up, stripBoxes[j].face, up1: stripBoxes[j].up, builder.positions) {
                    throw ModelingError("drawStrip quad \(k) would fold over quad \(j); draw a gentler curve or use a narrower amount")
                }
            }
            stripBoxes.append((face, up, box))
            prevNormal = fn
        }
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
        var open = openVertices()
        var taken = Set<Int>()
        struct BoundEdge { let a, b: Int; let up: D3; let box: RetopoBox }
        var boundEdges: [BoundEdge] = []
        for e in 0..<edgeCount where isBoundary(edge: e) {
            let (a, b) = edgeVertices(e)
            let mid = (positions[a] + positions[b]) * 0.5
            let up = surface.map { D3($0.nearest(mid).normal) } ?? D3(faceNormal(cornerFaces[edgeCorners[e]]))
            boundEdges.append(BoundEdge(a: a, b: b, up: up, box: RetopoBox([a, b], positions)))
        }
        var placed: [(face: [Int], up: D3, box: RetopoBox)] = []
        for run in runs {
            let sourceEdges = run.edges.map { edges[$0] }
            // The chain of vertices and, per edge, the face it borders.
            var chain = run.edges.map { corners[$0] }
            if !run.closed { chain.append(target(run.edges.last!)) }
            var normals = run.edges.map { faceNormal(cornerFaces[$0]) }
            let part = parts[cornerFaces[run.edges[0]]]
            let inChain = Set(chain)
            for row in 0..<rows {
                let p = chain.map { builder.positions[$0] }
                let count = run.closed ? chain.count : chain.count - 1
                var outs: [V3] = []
                for e in 0..<count {
                    let d = p[(e + 1) % chain.count] - p[e]
                    let up = surface?.nearest((p[e] + p[(e + 1) % chain.count]) / 2).normal ?? normals[e]
                    outs.append(normalized(cross(d, up)))
                }
                var dirs: [V3] = [], reaches: [Float] = []
                for v in chain.indices {
                    let before = run.closed ? (v + count - 1) % count : v - 1, after = v < count ? v : -1
                    let around = [before, after].filter { $0 >= 0 && $0 < count }.map { outs[$0] }
                    var direction = normalized(around.reduce(.zero, +))
                    if direction == .zero { direction = around[0] }
                    let miter = around.map { dot(direction, $0) }.min() ?? 1
                    dirs.append(direction)
                    reaches.append(step / max(0.5, miter))
                }
                func march(_ v: Int, _ distance: Float) -> V3 {
                    var q = p[v], direction = dirs[v]
                    if distance > 0 {
                        let pieces = 4
                        for _ in 0..<pieces {
                            q += direction * (distance / Float(pieces))
                            if let surface {
                                let landed = surface.nearest(q)
                                q = landed.position
                                direction = normalized(direction - landed.normal * dot(direction, landed.normal))
                            }
                        }
                    }
                    if let surface, let axis = surface.axis {
                        if p[v][axis] == 0 { q = surface.centred(q) }
                        else if (p[v][axis] > 0 && q[axis] < 0) || (p[v][axis] < 0 && q[axis] > 0) { q = surface.centred(q) }
                    }
                    return q
                }
                let chainSet = Set(chain)
                let candidatesOpen = open.filter { !inChain.contains($0) && !chainSet.contains($0) }
                let baseCount = builder.positions.count
                func evaluate(_ scales: [Float], allowJoin: [Bool]) -> (pos: [V3], joined: [Int?], bad: Set<Int>) {
                    var candPos = [V3](repeating: .zero, count: chain.count)
                    var candJoin = [Int?](repeating: nil, count: chain.count)
                    var localTaken = taken
                    for v in chain.indices {
                        let q = march(v, reaches[v] * scales[v])
                        if allowJoin[v], limit > 0, let j = joinable(q, among: candidatesOpen, limit: limit, taken: localTaken, in: builder.positions) {
                            localTaken.insert(j)
                            candJoin[v] = j
                            candPos[v] = builder.positions[j]
                        } else {
                            candPos[v] = q
                        }
                    }
                    var rowQuads: [(face: [Int], up: D3, box: RetopoBox)] = []
                    rowQuads.reserveCapacity(count)
                    var bad = Set<Int>()
                    var scratch = builder.positions
                    scratch.append(contentsOf: candPos)
                    for e in 0..<count {
                        let vn = (e + 1) % chain.count
                        let a = chain[e], b = chain[vn]
                        let c = candJoin[e] ?? (baseCount + e), d = candJoin[vn] ?? (baseCount + vn)
                        let q = [b, a, c, d]
                        let center = (scratch[b] + scratch[a] + scratch[c] + scratch[d]) * 0.25
                        let up = surface.map { D3($0.nearest(center).normal) } ?? D3(normalized(normals[e]))
                        let box = RetopoBox(q, scratch)
                        rowQuads.append((q, up, box))
                        if a == c || a == d || b == c || b == d || c == d || retopoFaceFolded(q, scratch, up: up) {
                            bad.insert(e)
                            continue
                        }
                        for prev in placed where box.overlaps(prev.box) {
                            if retopoQuadsOverlapOnSurface(q, up0: up, prev.face, up1: prev.up, scratch) { bad.insert(e); break }
                        }
                        if bad.contains(e) { continue }
                        let newEdges = [(a, c), (b, d), (c, d)]
                        for be in boundEdges where box.overlaps(be.box) {
                            for (u, w) in newEdges where u != be.a && u != be.b && w != be.a && w != be.b {
                                if retopoEdgesCrossOnSurface(scratch[u], scratch[w], upA: up, positions[be.a], positions[be.b], upB: be.up) {
                                    bad.insert(e); break
                                }
                            }
                            if bad.contains(e) { break }
                        }
                    }
                    for e in 0..<count where !bad.contains(e) {
                        for f in (e + 1)..<count where !bad.contains(f) && rowQuads[e].box.overlaps(rowQuads[f].box) {
                            if retopoQuadsOverlapOnSurface(rowQuads[e].face, up0: rowQuads[e].up, rowQuads[f].face, up1: rowQuads[f].up, scratch) {
                                bad.insert(e); bad.insert(f)
                            }
                        }
                    }
                    return (candPos, candJoin, bad)
                }
                var scales = [Float](repeating: 1, count: chain.count)
                var allowJoin = [Bool](repeating: true, count: chain.count)
                var trial = evaluate(scales, allowJoin: allowJoin)
                if !trial.bad.isEmpty {
                    // First drop joins only on vertices whose new quad folded, keeping valid joins intact.
                    var dropped = false
                    for e in trial.bad {
                        for v in [e, (e + 1) % chain.count] where trial.joined[v] != nil {
                            allowJoin[v] = false; dropped = true
                        }
                    }
                    if dropped { trial = evaluate(scales, allowJoin: allowJoin) }
                }
                if !trial.bad.isEmpty {
                    let noJoin = [Bool](repeating: false, count: chain.count)
                    var local = scales
                    for _ in 0..<12 {
                        for e in trial.bad {
                            local[e] *= 0.6
                            local[(e + 1) % chain.count] *= 0.6
                        }
                        if (local.min() ?? 0) < 0.005 { break }
                        trial = evaluate(local, allowJoin: allowJoin)
                        if trial.bad.isEmpty { scales = local; break }
                        let plain = evaluate(local, allowJoin: noJoin)
                        if plain.bad.isEmpty { scales = local; trial = plain; break }
                    }
                }
                if !trial.bad.isEmpty {
                    // Uniform binary search to stop the row short right before it folds or crosses.
                    let noJoin = [Bool](repeating: false, count: chain.count)
                    var lo: Float = 0.01, hi: Float = 1.0
                    var bestTrial: (pos: [V3], joined: [Int?], scale: Float)?
                    for _ in 0..<10 {
                        let mid = (lo + hi) * 0.5
                        let uniform = [Float](repeating: mid, count: chain.count)
                        let withJoin = evaluate(uniform, allowJoin: allowJoin)
                        if withJoin.bad.isEmpty {
                            bestTrial = (withJoin.pos, withJoin.joined, mid); lo = mid
                        } else {
                            let plain = evaluate(uniform, allowJoin: noJoin)
                            if plain.bad.isEmpty { bestTrial = (plain.pos, plain.joined, mid); lo = mid }
                            else { hi = mid }
                        }
                    }
                    if bestTrial == nil {
                        let tiny = [Float](repeating: 0.01, count: chain.count)
                        let withJoin = evaluate(tiny, allowJoin: allowJoin)
                        if withJoin.bad.isEmpty { bestTrial = (withJoin.pos, withJoin.joined, 0.01) }
                        else {
                            let plain = evaluate(tiny, allowJoin: noJoin)
                            if plain.bad.isEmpty { bestTrial = (plain.pos, plain.joined, 0.01) }
                        }
                    }
                    if let bestTrial {
                        trial = (bestTrial.pos, bestTrial.joined, [])
                        scales = [Float](repeating: bestTrial.scale, count: chain.count)
                    }
                }
                if !trial.bad.isEmpty {
                    if row > 0 { break }
                    let names = trial.bad.map { sourceEdges[$0] }.sorted()
                    let list = names.map(String.init).joined(separator: ", ")
                    throw ModelingError("extendLoop would fold or cross at edge\(names.count == 1 ? "" : "s") \(list); use a shorter amount or smaller limit")
                }
                var next: [Int] = []
                for v in chain.indices {
                    if let j = trial.joined[v] {
                        taken.insert(j)
                        next.append(j)
                    } else {
                        next.append(builder.vertex(trial.pos[v]))
                    }
                }
                for e in 0..<count {
                    let a = chain[e], b = chain[(e + 1) % chain.count], c = next[e], d = next[(e + 1) % chain.count]
                    guard Set([a, b, c, d]).count == 4 else {
                        throw ModelingError("extendLoop row folds onto itself at edge \(sourceEdges[e]); use a shorter amount")
                    }
                    let q = [b, a, c, d]
                    builder.face(q, [V2](repeating: .zero, count: 4), part: part)
                    let center = (builder.positions[b] + builder.positions[a] + builder.positions[c] + builder.positions[d]) * 0.25
                    let up = surface.map { D3($0.nearest(center).normal) } ?? D3(normalized(normals[e]))
                    placed.append((q, up, RetopoBox(q, builder.positions)))
                }
                normals = (0..<count).map { e in
                    let a = builder.positions[chain[e]], b = builder.positions[chain[(e + 1) % chain.count]]
                    let c = builder.positions[next[e]], d = builder.positions[next[(e + 1) % chain.count]]
                    return normalized(cross(a - d, c - b))
                }
                chain = next
                if (scales.max() ?? 1) < 0.05 { break }
            }
            for v in chain where v >= vertexCount { open.append(v) }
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
        let activeVerts = (0..<vertexCount).filter { !held[$0] }
        guard !activeVerts.isEmpty else { return self }
        var rings = [[Int]](repeating: [], count: vertexCount)
        var movable: [Int] = []
        movable.reserveCapacity(activeVerts.count)
        for v in activeVerts {
            let nb = neighbors(v)
            if !nb.isEmpty { rings[v] = nb; movable.append(v) }
        }
        guard !movable.isEmpty else { return self }
        var p = positions
        var vNormals = [V3](repeating: .zero, count: vertexCount)
        if let surface {
            for v in movable { vNormals[v] = surface.nearest(p[v]).normal }
        } else {
            for v in movable { vNormals[v] = vertexNormal(v) }
        }
        // Only faces touching at least one movable vertex can change; skip untouched faces completely.
        var activeFaceVerts: [[Int]] = []
        var incident = [[Int]](repeating: [], count: vertexCount)
        var initialFacing: [Bool] = []
        var initialUnfolded: [Bool] = []
        var cachedCenter: [V3] = []
        var cachedUp: [D3] = []
        if let surface {
            for f in 0..<faceCount {
                let range = face(f)
                guard range.count >= 3 else { continue }
                var touches = false
                for h in range where !held[corners[h]] { touches = true; break }
                guard touches else { continue }
                let vs = Array(range.map { corners[$0] })
                let slot = activeFaceVerts.count
                activeFaceVerts.append(vs)
                let (twiceArea, center) = retopoFaceMetrics(vs, p)
                let cf = V3(center)
                let up = D3(surface.nearest(cf).normal)
                cachedCenter.append(cf)
                cachedUp.append(up)
                let fArea = V3(twiceArea * 0.5)
                let facing = length(fArea) > 0 && dot(normalized(fArea), V3(up)) > 0
                let unfolded = (vs.count == 3 || vs.count == 4) ? !retopoFaceFolded(vs, p, up: up) : facing
                initialFacing.append(facing)
                initialUnfolded.append(unfolded)
                for v in vs where !held[v] { incident[v].append(slot) }
            }
        }
        let centerEpsSq = (surface.map { $0.size } ?? 1) * 5e-4
        let stepEpsSq = (surface.map { $0.size } ?? 1) * 3e-5
        let centerTolSq = centerEpsSq * centerEpsSq
        let stepTolSq = stepEpsSq * stepEpsSq
        func preserves(_ slot: Int, _ pts: [V3], surface: RetopologySurface) -> Bool {
            let needFacing = initialFacing[slot], needUnfolded = initialUnfolded[slot]
            if !needFacing && !needUnfolded { return true }
            let vs = activeFaceVerts[slot]
            let (twiceArea, center) = retopoFaceMetrics(vs, pts)
            let cf = V3(center)
            let up: D3
            let dc = cf - cachedCenter[slot]
            if dot(dc, dc) <= centerTolSq {
                up = cachedUp[slot]
            } else {
                up = D3(surface.nearest(cf).normal)
                cachedCenter[slot] = cf
                cachedUp[slot] = up
            }
            let fArea = V3(twiceArea * 0.5)
            let facing = length(fArea) > 0 && dot(normalized(fArea), V3(up)) > 0
            let unfolded = (vs.count == 3 || vs.count == 4) ? !retopoFaceFolded(vs, pts, up: up) : facing
            return (!needFacing || facing) && (!needUnfolded || unfolded)
        }
        let symAxis = surface?.axis
        var movedVert = [Bool](repeating: false, count: vertexCount)
        for _ in 0..<rounds {
            var next = p
            var nextNormals = vNormals
            var movedAny = false
            for v in movable { movedVert[v] = false }
            for v in movable {
                let nb = rings[v]
                let mean = nb.reduce(V3.zero) { $0 + p[$1] } / Float(nb.count)
                let up = vNormals[v]
                var step = (mean - p[v]) * amount
                step -= up * dot(step, up)
                guard surface == nil || dot(step, step) > stepTolSq else { continue }
                guard let surface else {
                    let q = p[v] + step
                    if q != p[v] { next[v] = q; movedVert[v] = true; movedAny = true }
                    continue
                }
                let hit = surface.nearest(p[v] + step)
                var q = hit.position
                var qn = hit.normal
                if let axis = symAxis, p[v][axis] == 0 {
                    let c = surface.centred(q)
                    if c != q { q = c; qn = surface.nearest(q).normal }
                }
                if q != p[v] {
                    next[v] = q
                    nextNormals[v] = qn
                    movedVert[v] = true
                    movedAny = true
                }
            }
            if !movedAny { break }
            guard let surface else { p = next; continue }
            var allOk = true
            for slot in activeFaceVerts.indices {
                var dirty = false
                for v in activeFaceVerts[slot] where movedVert[v] { dirty = true; break }
                if dirty && !preserves(slot, next, surface: surface) { allOk = false; break }
            }
            if allOk {
                p = next
                vNormals = nextNormals
                continue
            }
            var stepMoved = false
            for v in movable {
                let start = p[v], startN = vNormals[v]
                let nb = rings[v]
                let mean = nb.reduce(V3.zero) { $0 + p[$1] } / Float(nb.count)
                var raw = mean - start
                raw -= startN * dot(raw, startN)
                var alpha = amount
                var kept = false
                for _ in 0..<5 {
                    let hit = surface.nearest(start + raw * alpha)
                    var q = hit.position
                    var qn = hit.normal
                    if let axis = symAxis, start[axis] == 0 {
                        let c = surface.centred(q)
                        if c != q { q = c; qn = surface.nearest(q).normal }
                    }
                    p[v] = q
                    if incident[v].allSatisfy({ preserves($0, p, surface: surface) }) {
                        vNormals[v] = qn
                        kept = true
                        if q != start { stepMoved = true }
                        break
                    }
                    alpha *= 0.5
                }
                if !kept { p[v] = start }
            }
            if !stepMoved { break }
        }
        return try moving(p)
    }
}
