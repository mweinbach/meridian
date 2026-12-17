#if os(macOS)
import Foundation
import Meridian

/// The part of the view a drag selects: a rectangle or a freehand outline, in view points.
enum ScreenRegion: Equatable {
    case box(V2, V2)
    case lasso([V2])

    var bounds: (low: V2, high: V2) {
        switch self {
        case .box(let a, let b): return (pointwiseMin(a, b), pointwiseMax(a, b))
        case .lasso(let outline):
            let first = outline.first ?? .zero
            return (outline.reduce(first) { pointwiseMin($0, $1) }, outline.reduce(first) { pointwiseMax($0, $1) })
        }
    }

    func contains(_ p: V2) -> Bool {
        let (low, high) = bounds
        guard p.x >= low.x, p.y >= low.y, p.x <= high.x, p.y <= high.y else { return false }
        guard case .lasso(let outline) = self else { return true }
        return !crossings(at: p.y, outline).filter { $0 < p.x }.count.isMultiple(of: 2)
    }

    /// Where a horizontal line meets the outline, in increasing x.
    private func crossings(at y: Float, _ outline: [V2]) -> [Float] {
        var found: [Float] = []
        for i in outline.indices {
            let a = outline[i], b = outline[(i + 1) % outline.count]
            if (a.y <= y) != (b.y <= y) { found.append(a.x + (y - a.y) / (b.y - a.y) * (b.x - a.x)) }
        }
        return found.sorted()
    }

    /// Runs of covered pixel centers on each row of a buffer `scale` pixels per point.
    func spans(scale: Float, width: Int, height: Int, _ body: (_ y: Int, _ columns: ClosedRange<Int>) -> Void) {
        let (low, high) = bounds
        let top = max(0, Int((low.y * scale).rounded(.down))), bottom = min(height - 1, Int((high.y * scale).rounded(.up)))
        guard top <= bottom else { return }
        func columns(_ a: Float, _ b: Float) -> ClosedRange<Int>? {
            let first = max(0, Int((a * scale - 0.5).rounded(.up))), last = min(width - 1, Int((b * scale - 0.5).rounded(.down)))
            return first <= last ? first...last : nil
        }
        for y in top...bottom {
            let line = (Float(y) + 0.5) / scale
            guard line >= low.y, line <= high.y else { continue }
            switch self {
            case .box: if let run = columns(low.x, high.x) { body(y, run) }
            case .lasso(let outline):
                let cuts = crossings(at: line, outline)
                for i in stride(from: 0, to: cuts.count - 1, by: 2) {
                    if let run = columns(cuts[i], cuts[i + 1]) { body(y, run) }
                }
            }
        }
    }

    /// True when the segment touches the region.
    func crosses(_ a: V2, _ b: V2) -> Bool {
        if contains(a) || contains(b) { return true }
        func intersect(_ p: V2, _ q: V2) -> Bool {
            func side(_ u: V2, _ v: V2, _ w: V2) -> Float { (v.x - u.x) * (w.y - u.y) - (v.y - u.y) * (w.x - u.x) }
            return (side(a, b, p) > 0) != (side(a, b, q) > 0) && (side(p, q, a) > 0) != (side(p, q, b) > 0)
        }
        let outline: [V2]
        switch self {
        case .lasso(let points): outline = points
        case .box:
            let (low, high) = bounds
            outline = [low, V2(high.x, low.y), high, V2(low.x, high.y)]
        }
        return outline.indices.contains { intersect(outline[$0], outline[($0 + 1) % outline.count]) }
    }
}

extension MeshProjection {
    /// Closest point of an edge to a view point: distance in points, and where along it in pixels.
    private func approach(_ ends: SIMD2<Int32>, to point: V2) -> (distance: Float, pixel: V2, depth: Float)? {
        guard let (a, b) = segment(ends) else { return nil }
        let p = project(a), q = project(b), target = point * scale, d = q - p
        let span = d.x * d.x + d.y * d.y
        let t = span > 0 ? min(1, max(0, ((target.x - p.x) * d.x + (target.y - p.y) * d.y) / span)) : 0
        let at = p + d * t, gap = at - target
        // Reciprocal depth is linear along a screen segment.
        let depth = 1 / ((1 - t) / a.z + t / b.z)
        return ((gap.x * gap.x + gap.y * gap.y).squareRoot() / scale, at, depth)
    }

    /// The element of one kind under a view point, within `radius` points. Faces are the one
    /// drawn at that pixel. Occluded elements are skipped unless `xray`.
    func nearest(_ element: PolyElement, to point: V2, in geometry: MeshGeometry, radius: Float = 12, xray: Bool = false) -> Int? {
        var best: (score: Float, index: Int)?
        // Among near ties the element closer to the eye wins.
        func consider(_ i: Int, _ distance: Float, _ depth: Float) {
            let score = distance + min(1, depth / 1e4)
            if distance <= radius, score < best?.score ?? .infinity { best = (score, i) }
        }
        func vertex(_ v: Int) {
            guard view[v].z > near else { return }
            let gap = pixels[v] / scale - point, distance = (gap.x * gap.x + gap.y * gap.y).squareRoot()
            if distance <= radius, xray || vertexVisible(v) { consider(v, distance, view[v].z) }
        }
        func edge(_ e: Int) {
            guard let found = approach(geometry.ends[e], to: point), found.distance <= radius else { return }
            if xray || visible(found.pixel, depth: found.depth) { consider(e, found.distance, found.depth) }
        }
        // A visible vertex or edge belongs to a face drawn beside it, so the faces showing
        // round the pointer name every candidate without a pass over the whole mesh. Only a
        // pointer with no face near it, or x-ray, looks at everything.
        let mesh = geometry.mesh, drawn = xray || element == .face ? [] : shown(near: point, within: radius + 2)
        switch element {
        case .vertex:
            if drawn.isEmpty { for v in view.indices { vertex(v) } }
            else { for v in Set(drawn.flatMap { mesh.face($0).map { mesh.corners[$0] } }) { vertex(v) } }
        case .edge:
            if drawn.isEmpty { for e in geometry.ends.indices { edge(e) } }
            else { for e in Set(drawn.flatMap { mesh.face($0).map { mesh.edges[$0] } }) { edge(e) } }
        case .face:
            if !xray { return face(at: point) }
            for f in 0..<geometry.mesh.faceCount {
                let center = center(f, of: geometry.mesh)
                guard center.z > near else { continue }
                let gap = project(center) / scale - point
                consider(f, (gap.x * gap.x + gap.y * gap.y).squareRoot(), center.z)
            }
            return best?.index ?? face(at: point)
        }
        return best?.index
    }

    /// The faces drawn within `reach` points of a view point.
    func shown(near point: V2, within reach: Float) -> Set<Int> {
        let r = Int((reach * scale).rounded(.up)), cx = Int((point.x * scale).rounded(.down)), cy = Int((point.y * scale).rounded(.down))
        var found = Set<Int>()
        guard cx + r >= 0, cy + r >= 0, cx - r < width, cy - r < height else { return found }
        for y in max(0, cy - r)...min(height - 1, cy + r) {
            for x in max(0, cx - r)...min(width - 1, cx + r) where (x - cx) * (x - cx) + (y - cy) * (y - cy) <= r * r {
                let face = faces[y * width + x]
                if face >= 0 { found.insert(Int(face)) }
            }
        }
        return found
    }

    /// Every element of one kind inside a region. Vertices lie inside it; edges lie wholly inside,
    /// or, if none do, cross it; faces show at least one pixel inside (their centre with `xray`).
    func elements(_ element: PolyElement, in region: ScreenRegion, of geometry: MeshGeometry, xray: Bool = false) -> [Int] {
        switch element {
        case .vertex:
            return view.indices.filter { v in
                view[v].z > near && region.contains(pixels[v] / scale) && (xray || vertexVisible(v))
            }
        case .edge:
            var inside: [Int] = [], touching: [Int] = []
            for e in geometry.ends.indices {
                guard let (a, b) = segment(geometry.ends[e]) else { continue }
                let p = project(a) / scale, q = project(b) / scale
                guard region.crosses(p, q) else { continue }
                // An end is shared with other edges, so only the edge's own span shows that it is in view.
                guard xray || [Float(0.25), 0.5, 0.75].contains(where: { t in
                    let sample = a + (b - a) * t
                    return visible(project(sample), depth: sample.z)
                }) else { continue }
                if region.contains(p) && region.contains(q) { inside.append(e) } else { touching.append(e) }
            }
            return inside.isEmpty ? touching : inside
        case .face:
            if xray {
                return (0..<geometry.mesh.faceCount).filter { f in
                    let center = center(f, of: geometry.mesh)
                    return center.z > near && region.contains(project(center) / scale)
                }
            }
            var seen = [Bool](repeating: false, count: geometry.mesh.faceCount)
            region.spans(scale: scale, width: width, height: height) { y, columns in
                for x in columns {
                    let face = faces[y * width + x]
                    if face >= 0 { seen[Int(face)] = true }
                }
            }
            return seen.indices.filter { seen[$0] }
        }
    }
}
#endif
