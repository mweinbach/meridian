import Foundation

extension TerrainEdit.Mode {
    var excludes: Bool { isRoute || self == .clear || self == .exclude }
}

extension TerrainField.Sculpt {
    func pavement(_ x: Double, _ z: Double) -> Bool {
        for i in nearby(x, z).reversed() {
            let stamp = stamps[i]
            guard let route = stamp.grade, let hit = route.nearest(x, z), hit.distance < stamp.edit.radius else { continue }
            return stamp.edit.mode == .road && hit.distance <= stamp.core
        }
        return false
    }

    /// Keep the complete stitched mesh for shoreline, collision and picking.
    /// Separate road faces for drawing only. No duplicate skin above the bed.
    func pavedPart(vertices: [Vertex], indices: [UInt32], material: Material, center: D3) -> TerrainPart {
        var soil = [UInt32](), paving = [UInt32]()
        for i in stride(from: 0, to: indices.count, by: 3) {
            let a = vertices[Int(indices[i])].position
            let b = vertices[Int(indices[i + 1])].position
            let c = vertices[Int(indices[i + 2])].position
            let mid = (a + b + c) / 3
            if pavement(center.x + Double(mid.x), center.z + Double(mid.z)) {
                paving.append(contentsOf: indices[i...i + 2])
            } else {
                soil.append(contentsOf: indices[i...i + 2])
            }
        }
        let mesh = Mesh(vertices: vertices, indices: indices)
        var part = TerrainPart(mesh: mesh, material: material, center: center)
        if !paving.isEmpty {
            if !soil.isEmpty { part.soil = Mesh(vertices: vertices, indices: soil) }
            part.paving = soil.isEmpty ? mesh : Mesh(vertices: vertices, indices: paving)
        }
        return part
    }
}

extension TerrainEdit {
    public var controls: [D3] {
        guard let knots else { return [] }
        return [D3(center.x, value, center.y)] + knots
    }

    /// The same sampled, distance-graded curve the viewport will commit.
    package var gradeGuide: [D3] {
        guard mode.isRoute, isValid else { return [] }
        return TerrainGrade(self).guide
    }

    var validRoute: Bool {
        guard let knots, (1...64).contains(knots.count), (2...32).contains(radius),
              (0.15...0.8).contains(falloff), abs(value) <= 1024 else { return false }
        var p = center, total = 0.0
        for knot in knots {
            let q = SIMD2(knot.x, knot.z)
            let d = hypot(q.x - p.x, q.y - p.y)
            guard abs(q.x) <= 1e13, abs(q.y) <= 1e13, abs(knot.y) <= 1024, (1...256).contains(d) else { return false }
            total += d
            p = q
        }
        return total <= 2048
    }
}

/// A single projected centreline shared by grading and arc-length placement.
/// Work relative to the first knot so small bends survive at large origins.
struct TerrainGrade {
    struct Sample {
        let distance, y: Double
    }

    private struct Span {
        let start, vector: SIMD2<Double>
        let inverseLength2, elevation, rise: Double
    }

    private struct Section {
        let range: Range<Int>
        let low, high: SIMD2<Double>
    }

    let path: RecipePath
    let origin: SIMD2<Double>
    private let spans: [Span]
    private let sections: [Section]
    let cells: [SIMD2<Double>: [Int]]

    var guide: [D3] {
        var points = spans.map { D3(origin.x + $0.start.x, $0.elevation, origin.y + $0.start.y) }
        if let last = spans.last {
            let end = origin + last.start + last.vector
            points.append(D3(end.x, last.elevation + last.rise, end.y))
        }
        return points
    }

    init(_ edit: TerrainEdit) {
        let points = edit.controls
        origin = edit.center
        let start = points[0]
        let flat = points.map { D3($0.x - start.x, 0, $0.z - start.z) }
        let curve = RecipePath(flat, spline: true, closed: false)
        path = curve
        var pieces = [Span]()
        var blocks = [Section]()
        var index = [SIMD2<Double>: [Int]]()
        let reach = edit.radius + 8
        let samples = (curve.points.count - 1) / (points.count - 1)
        for i in 1..<points.count {
            let first = (i - 1) * samples, last = i * samples
            // Interpolate grade in plan distance. Unequal knot spacing cannot
            // reverse the fall of a downstream bed or overshoot either lock.
            let length = curve.lengths[last] - curve.lengths[first]
            let slope = (points[i].y - points[i - 1].y) / length
            let n = pieces.count
            var low = SIMD2<Double>(repeating: .infinity), high = -low
            for j in first..<last {
                let a = curve.points[j], b = curve.points[j + 1]
                low = pointwiseMin(low, SIMD2(a.x, a.z))
                high = pointwiseMax(high, SIMD2(a.x, a.z))
                let delta = SIMD2(b.x - a.x, b.z - a.z)
                let d2 = (delta * delta).sum()
                if d2 == 0 { continue }
                let y = points[i - 1].y + (curve.lengths[j] - curve.lengths[first]) * slope
                let k = pieces.count
                pieces.append(Span(start: SIMD2(a.x, a.z), vector: delta, inverseLength2: 1 / d2,
                                   elevation: y, rise: slope * d2.squareRoot()))
                let x0 = Int(floor((start.x + min(a.x, b.x) - reach) / 32))
                let x1 = Int(floor((start.x + max(a.x, b.x) + reach) / 32))
                let z0 = Int(floor((start.z + min(a.z, b.z) - reach) / 32))
                let z1 = Int(floor((start.z + max(a.z, b.z) + reach) / 32))
                for z in z0...z1 {
                    for x in x0...x1 { index[SIMD2(Double(x), Double(z)), default: []].append(k) }
                }
            }
            let end = curve.points[last]
            blocks.append(Section(range: n..<pieces.count, low: pointwiseMin(low, SIMD2(end.x, end.z)),
                                  high: pointwiseMax(high, SIMD2(end.x, end.z))))
        }
        spans = pieces
        sections = blocks
        cells = index
    }

    func nearest(_ x: Double, _ z: Double, coarse: Bool = false) -> Sample? {
        let point = SIMD2(x, z) - origin
        var best = Double.infinity, level = 0.0
        func project(_ index: Int) {
            let span = spans[index]
            let offset = point - span.start
            let t = min(1, max(0, (offset * span.vector).sum() * span.inverseLength2))
            let d = offset - span.vector * t
            let d2 = (d * d).sum()
            if d2 < best { best = d2; level = span.elevation + t * span.rise }
        }
        if coarse {
            // Long clipmap edges can reach beyond the fine 32 m buckets.
            // Prune by span bounds, retaining authored order for exact ties.
            for section in sections {
                let d = pointwiseMax(SIMD2<Double>.zero, pointwiseMax(section.low - point, point - section.high))
                if (d * d).sum() <= best {
                    for i in section.range { project(i) }
                }
            }
        } else {
            let key = SIMD2(floor(x / 32), floor(z / 32))
            guard let local = cells[key] else { return nil }
            for i in local { project(i) }
        }
        return Sample(distance: best.squareRoot(), y: level)
    }
}
