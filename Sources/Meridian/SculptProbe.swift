import Foundation

/// What the surface is like at one point.
public struct SculptProbe: Sendable, Equatable {
    public let position: V3
    /// Smooth unit normal.
    public let normal: V3
    public let face: Int
    public let group: Int32
    /// 0 free ... 1 held, blended across the triangle.
    public let mask: Float
    /// Mean bend of the surface over about three mean edges around the point, 1/m:
    /// above 0 on a bump, below in a hollow, 1/r on a ball of radius r.
    public let curvature: Float
    /// Metres straight in to the far side, or nil where nothing lies behind.
    public let thickness: Float?
    /// The point as a landmark would hold it.
    public let landmark: SculptLandmark
}

/// Counts and sizes of a sculpt.
public struct SculptStatistics: Sendable, Equatable {
    public struct Group: Sendable, Equatable {
        public let group: Int32
        public let faces: Int
        /// Mean of the face centres.
        public let center: V3
        public let low, high: V3
    }

    public let vertices, faces, triangles, edges: Int
    public let low, high: V3
    public let shortestEdge, meanEdge, longestEdge: Float
    /// Vertices with any mask, and the mean mask over all of them.
    public let masked: Int
    public let maskCoverage: Float
    /// Ascending by group number.
    public let groups: [Group]
    /// Vertices on an open border; 0 for a closed surface.
    public let borderVertices: Int
    /// Whether a form was saved by `keepForm` for the restore brush.
    public let hasSavedForm: Bool
}

/// How far a sculpt is from its own mirror image across a plane.
public struct SculptSymmetry: Sendable, Equatable {
    /// Vertices measured.
    public let samples: Int
    /// Distance from a mirrored vertex to the surface, metres.
    public let mean, largest: Float
    /// The vertex position that is farthest from its mirror image.
    public let worst: V3
}

/// What changed between two states of a sculpt with the same vertices.
public struct SculptMotion: Sendable, Equatable {
    /// Vertices that moved, and how far, metres.
    public let moved: Int
    public let largest, mean: Float
    /// Bounds of the moved vertices where they are now. Nil when none moved.
    public let low, high: V3?
    /// Vertices whose mask changed and faces whose group changed.
    public let masks, groups: Int
}

extension Sculpt {
    /// Mean curvature at a vertex from its ring of neighbors, 1/m.
    public func curvature(at v: Int) -> Float {
        guard isVertexAlive(v) else { return 0 }
        let view = view, p = view.position(v), n = view.normal(v)
        var along = 0.0, spread = 0.0
        view.forEachNeighbor(v) { u, _ in
            let d = view.position(Int(u)) - p
            along += Double(dot(d, n))
            spread += Double(dot(d, d))
        }
        return spread > 0 ? Float(-2 * along / spread) : 0
    }

    /// Mean curvature at a surface point from the vertices within `reach` of
    /// it, 1/m. A wider reach averages out the unevenness of a single ring.
    public func curvature(at point: V3, normal: V3, within reach: Float) -> Float {
        var along = 0.0, spread = 0.0
        for v in vertices(within: reach, of: point) {
            let d = position(v) - point, height = dot(d, normal)
            along += Double(height)
            spread += Double(dot(d, d) - height * height)
        }
        return spread > 0 ? Float(-2 * along / spread) : 0
    }

    /// Everything `SculptProbe` reports at a point `raycast` or `closest` found.
    public func probe(_ hit: Hit) -> SculptProbe {
        let c = hit.vertices, w = hit.weights
        let a = Int(c.x), b = Int(c.y), d = Int(c.z)
        let blendedMask = mask(a) * w.x + mask(b) * w.y + mask(d) * w.z
        let edge = max(edgeLength, 1e-7)
        let bend = curvature(at: hit.position, normal: hit.normal, within: 3 * edge)
        // Start a little under the surface so the ray does not meet the face it leaves.
        let step = max(edge * 0.01, 1e-7)
        let far = raycast(from: hit.position - hit.normal * step, direction: -hit.normal)
        return SculptProbe(position: hit.position, normal: hit.normal, face: hit.face, group: group(hit.face), mask: blendedMask,
                           curvature: bend, thickness: far.map { $0.distance + step },
                           landmark: SculptLandmark(vertices: c, weights: w))
    }

    /// Counts, bounds, edge lengths, mask coverage and face groups.
    public func statistics() -> SculptStatistics {
        let view = view, n = vertexSlotCount, m = faceSlotCount, liveN = vertexCount
        var edges = 0, total = 0.0, shortest = Float.infinity, longest: Float = 0
        var masked = 0, held = 0.0, borders = 0
        for v in 0..<n where view.isAlive(v) {
            let p = view.vertex(v)
            if p.w > 0 { masked += 1 }
            held += Double(p.w)
            if view.isBorder(v) { borders += 1 }
            view.forEachNeighbor(v) { u, _ in
                if Int(u) > v {
                    let d = length(view.position(Int(u)) - p.xyz)
                    edges += 1
                    total += Double(d)
                    shortest = min(shortest, d)
                    longest = max(longest, d)
                }
            }
        }
        var found: [Int32: (faces: Int, sum: D3, low: V3, high: V3)] = [:]
        if let dv = view.dynamic {
            for f in 0..<m {
                let t = dv.tri(f)
                guard t.x >= 0 else { continue }
                let pa = view.position(Int(t.x)), pb = view.position(Int(t.y)), pc = view.position(Int(t.z))
                let centre = (pa + pb + pc) / 3
                let low = pointwiseMin(pointwiseMin(pa, pb), pc), high = pointwiseMax(pointwiseMax(pa, pb), pc)
                let key = groups[f]
                if let old = found[key] {
                    found[key] = (old.faces + 1, old.sum + D3(centre), pointwiseMin(old.low, low), pointwiseMax(old.high, high))
                } else {
                    found[key] = (1, D3(centre), low, high)
                }
            }
        } else {
            for f in 0..<m {
                let c = view.faces[f], sides = c.w < 0 ? 3 : 4
                var centre = V3.zero, low = V3(repeating: .infinity), high = V3(repeating: -.infinity)
                for k in 0..<sides {
                    let p = view.position(Int(c[k]))
                    centre += p
                    low = pointwiseMin(low, p)
                    high = pointwiseMax(high, p)
                }
                centre /= Float(sides)
                let key = groups[f]
                if let old = found[key] {
                    found[key] = (old.faces + 1, old.sum + D3(centre), pointwiseMin(old.low, low), pointwiseMax(old.high, high))
                } else {
                    found[key] = (1, D3(centre), low, high)
                }
            }
        }
        let list = found.keys.sorted().map { key -> SculptStatistics.Group in
            let g = found[key]!
            return SculptStatistics.Group(group: key, faces: g.faces, center: V3(g.sum / Double(g.faces)), low: g.low, high: g.high)
        }
        let box = bounds
        return SculptStatistics(vertices: liveN, faces: faceCount, triangles: triangleCount, edges: edges, low: box.low, high: box.high,
                                shortestEdge: edges > 0 ? shortest : 0, meanEdge: edges > 0 ? Float(total / Double(edges)) : 0,
                                longestEdge: longest, masked: masked, maskCoverage: Float(held / Double(max(1, liveN))), groups: list,
                                borderVertices: borders, hasSavedForm: storesBase)
    }

    /// Mirror up to `samples` vertices, evenly spaced through the vertex
    /// order, across the plane where coordinate `axis` (0 x, 1 y, 2 z) equals
    /// `pivot`, and measure how far each lands from the surface.
    public func symmetry(axis: Int, pivot: Float = 0, samples: Int = 4096) -> SculptSymmetry {
        precondition((0...2).contains(axis) && samples > 0)
        if let d = dynamic, !d.isCompact {
            let live = (0..<d.vertexSlotCount).filter { d.vertexCorner[$0] >= 0 }
            let step = max(1, live.count / samples), count = (live.count + step - 1) / step
            let distances = formParallelMap(count, threads: count > 256 ? ProcessInfo.processInfo.activeProcessorCount : 1) { i -> Float in
                var p = position(live[i * step])
                p[axis] = 2 * pivot - p[axis]
                return closest(to: p)?.distance ?? 0
            }
            var total = 0.0, largest: Float = -1, worst = 0
            for (i, dist) in distances.enumerated() {
                total += Double(dist)
                if dist > largest { (largest, worst) = (dist, i) }
            }
            return SculptSymmetry(samples: count, mean: Float(total / Double(max(1, count))), largest: max(0, largest),
                                  worst: live.isEmpty ? .zero : position(live[worst * step]))
        }
        let step = max(1, vertexCount / samples), count = (vertexCount + step - 1) / step
        let distances = [Float](unsafeUninitializedCapacity: count) { buffer, done in
            nonisolated(unsafe) let out = buffer.baseAddress!
            sculptParallel(count, grain: 64) { i in
                var p = position(i * step)
                p[axis] = 2 * pivot - p[axis]
                (out + i).initialize(to: closest(to: p)?.distance ?? 0)
            }
            done = count
        }
        var total = 0.0, largest: Float = -1, worst = 0
        for (i, d) in distances.enumerated() {
            total += Double(d)
            if d > largest { (largest, worst) = (d, i) }
        }
        return SculptSymmetry(samples: count, mean: Float(total / Double(max(1, count))), largest: max(0, largest),
                              worst: position(worst * step))
    }

    /// What differs from an earlier state of the same surface, or nil when
    /// `before` has other vertices, as after a remesh.
    public func motion(since before: Sculpt) -> SculptMotion? {
        guard sharesTopology(with: before) else { return nil }
        var moved = 0, masks = 0, total = 0.0, largest: Float = 0
        var low = V3(repeating: .infinity), high = V3(repeating: -.infinity)
        for page in vertices.replaced(since: before.vertices) {
            let old = before.vertices.table[page], new = vertices.table[page]
            for v in vertices.range(page) where isVertexAlive(v) {
                let a = old[v & 255], b = new[v & 255]
                if a.w != b.w { masks += 1 }
                guard a.xyz != b.xyz else { continue }
                let d = length(b.xyz - a.xyz)
                moved += 1
                total += Double(d)
                largest = max(largest, d)
                low = pointwiseMin(low, b.xyz)
                high = pointwiseMax(high, b.xyz)
            }
        }
        var regrouped = 0
        for page in groups.replaced(since: before.groups) {
            let old = before.groups.table[page], new = groups.table[page]
            for f in groups.range(page) where isFaceAlive(f) && old[f & 255] != new[f & 255] { regrouped += 1 }
        }
        return SculptMotion(moved: moved, largest: largest, mean: moved > 0 ? Float(total / Double(moved)) : 0,
                            low: moved > 0 ? low : nil, high: moved > 0 ? high : nil, masks: masks, groups: regrouped)
    }
}

// MARK: Tints

/// Where a surface moved out of and into an earlier one, as tints.
public struct SculptDifference: Sendable {
    /// One tint per vertex: warm where the surface moved out, cool where it moved in.
    public let tints: [VertexTint]
    /// Farthest any vertex moved out and in, metres.
    public let outward, inward: Float
    /// The distance drawn at full strength, metres.
    public let full: Float
}

extension Sculpt {
    /// Signed distance of every vertex from an earlier state: along its normal
    /// when `before` has the same vertices, otherwise from the nearest point of
    /// `before`, above 0 outside it. `full` is the distance tinted at full
    /// strength, by default the largest there is.
    public func difference(since before: Sculpt, full: Float? = nil) -> SculptDifference {
        let n = vertexSlotCount, same = sharesTopology(with: before)
        let changed = same ? Set(vertices.replaced(since: before.vertices)) : []
        let view = view, old = before.view
        let signed = [Float](unsafeUninitializedCapacity: n) { buffer, done in
            nonisolated(unsafe) let out = buffer.baseAddress!
            sculptParallel(pageCount, grain: 8) { page in
                for v in view.range(page) {
                    var d: Float = 0
                    if !view.isAlive(v) {
                        (out + v).initialize(to: 0)
                        continue
                    }
                    if same {
                        if changed.contains(page) {
                            let step = view.position(v) - old.position(v)
                            if step != .zero {
                                let along = dot(step, view.normal(v))
                                d = along < 0 ? -length(step) : length(step)
                            }
                        }
                    } else if let hit = before.closest(to: view.position(v)) {
                        d = dot(view.position(v) - hit.position, hit.normal) < 0 ? -hit.distance : hit.distance
                    }
                    (out + v).initialize(to: d)
                }
            }
            done = n
        }
        var outward: Float = 0, inward: Float = 0
        for d in signed {
            outward = max(outward, d)
            inward = max(inward, -d)
        }
        let top = full ?? max(outward, inward)
        let warm = V3(1, 0.42, 0.08), cool = V3(0.1, 0.45, 1)
        let tints = signed.map { d -> VertexTint in
            guard d != 0, top > 0 else { return .none }
            // A square root keeps small moves visible beside large ones.
            return VertexTint(color: d > 0 ? warm : cool, strength: 0.92 * min(1, abs(d) / top).squareRoot())
        }
        return SculptDifference(tints: tints, outward: outward, inward: inward, full: top)
    }

    /// The mask as tints: held vertices turn a deep blue, so a mask reads at a glance in any shading.
    public func maskTints() -> [VertexTint] {
        let view = view, held = V3(0.06, 0.12, 0.55)
        return (0..<vertexSlotCount).map { view.isAlive($0) ? VertexTint(color: held, strength: 0.8 * view.vertex($0).w) : .none }
    }

    /// Face groups as tints, each group a hue of its own; a vertex takes the lowest-numbered face around it.
    public func groupTints() -> [VertexTint] {
        let view = view
        var slot: [Int32: Int] = [:]
        for (i, key) in Set(faceGroups).sorted().enumerated() { slot[key] = i }
        return (0..<vertexSlotCount).map { v in
            guard view.isAlive(v) else { return .none }
            var face = Int32.max
            view.forEachNeighbor(v) { _, f in if f >= 0 { face = min(face, f) } }
            return face == .max ? .none : VertexTint.group(slot[groups[Int(face)]] ?? 0)
        }
    }

    /// The drawable mesh with one tint per vertex slot laid over it, for a modeling view.
    public func mesh(tints: [VertexTint]) throws -> Mesh {
        let n = vertexSlotCount
        guard tints.count == n else {
            throw ModelingError("A tinted sculpt takes one tint per vertex: \(n), not \(tints.count)")
        }
        let extras = dynamic == nil ? topology.layout.extras : []
        var live = try LiveMesh(mesh())
        try live.tint([0..<(n + extras.count)], with: tints + extras.map { tints[Int($0)] })
        return live.mesh
    }
}

// MARK: For tools that aim strokes

extension Sculpt {
    /// Bytes `fileData()` would have, without making them.
    public var fileByteCount: Int {
        let n = vertexCount, m = faceCount
        if let d = dynamic {
            let parts = d.parts.count > 0 ? (2 * m + 3) & ~3 : 0
            return Self.fileHeader + 16 * n + 20 * m + parts + (storesBase ? 16 * n : 0)
        }
        let t = topology
        let parts = t.parts.count > 0 ? (2 * m + 3) & ~3 : 0
        return Self.fileHeader + 16 * n + 20 * m + parts + (t.uvs.count > 0 ? 32 * m : 0) + (storesBase ? 16 * n : 0)
    }

    /// Everything that differs from an earlier state of the same sculpt lineage,
    /// as one change that `undo` and `redo` take. Nil when `before` is an unrelated surface.
    public mutating func change(since before: Sculpt) -> SculptChange? {
        sharesDynamicLineage(with: before) ? SculptChange(from: before, to: &self) : nil
    }
}

extension SculptBrush {
    /// Brushes that carry what they touch along with the pointer, so their
    /// samples after the first are points in space rather than on the surface.
    public var followsPointer: Bool { isCaptured || self == .snakeHook }
}

extension BrushPath {
    /// Samples for a brush that follows the pointer. Points are taken as
    /// given. Of pixels, the first is put on the surface and the rest stay in
    /// the plane through that point that faces the view, which is where a
    /// pointer dragged across the picture would carry it.
    public func dragSamples(on surface: some BrushSurface) throws -> [BrushSample] {
        try validate()
        if let points {
            return points.enumerated().map { BrushSample($0.element, pressure: pressure?[$0.offset] ?? 1, tilt: tilt?[$0.offset], rotation: rotation?[$0.offset]) }
        }
        let view = view!, pixels = resolvedUVs()!, forward = view.camera.forward
        var firstHit: (index: Int, position: V3, normal: V3)?
        for (i, pixel) in pixels.enumerated() {
            let start = view.ray(through: pixel)
            if let hit = surface.brushPoint(from: start.origin, direction: start.direction) {
                firstHit = (i, hit.position, hit.normal)
                break
            }
        }
        guard let first = firstHit else {
            throw ModelingError("The path does not start on the surface")
        }
        return (first.index..<pixels.count).map { i in
            guard i > first.index else { return BrushSample(first.position, normal: first.normal, pressure: pressure?[i] ?? 1, tilt: tilt?[i], rotation: rotation?[i]) }
            let ray = view.ray(through: pixels[i])
            let along = dot(first.position - ray.origin, forward) / dot(ray.direction, forward)
            return BrushSample(ray.origin + ray.direction * along, normal: first.normal, pressure: pressure?[i] ?? 1, tilt: tilt?[i], rotation: rotation?[i])
        }
    }
}
