import Foundation

/// Bind once, before posing. A material split, UV duplicate or overlapping
/// lining can never send two points at the same location to different cells.
struct GarmentRig {
    static let columns = 20
    static let spans = 5
    static let count = columns * (spans + 1)

    struct Link {
        let a, b: Int
        let weightA, weightB: Float
    }

    struct Binding {
        let vertex: Int32
        let left, right: UInt16
        let u, v, weight: Float

        func interpolate(_ values: [V3]) -> V3 {
            let a = Int(left), b = Int(right)
            return mix(mix(values[a], values[b], u), mix(values[a + columns], values[b + columns], u), v) * weight
        }
    }

    let driver: Int
    let indices: [Int]
    let rest: [V3]
    let layers: [(part: Int, bindings: [Binding], refinement: RigRefinement?)]
    let links: [Link]
    let open: Bool
    let rigid: [Int: (mount: Binding, rest: Mesh)]
    let triangles: [SIMD3<Int32>]

    func left(_ i: Int) -> Int { i % Self.columns == 0 ? (open ? i : i + Self.columns - 1) : i - 1 }
    func right(_ i: Int) -> Int { i % Self.columns == Self.columns - 1 ? (open ? i : i + 1 - Self.columns) : i + 1 }

    init?(model: Model, settings s: GarmentSettings) {
        guard s.valid(for: model) else { return nil }
        let width = Self.columns, spans = Self.spans
        // The cage follows the same authored anchors at every draw detail.
        let samples = (model.control?.parts ?? model.parts)[s.parts[0]].mesh.vertices
        let height = (s.pinY - s.hemY) / Float(spans)
        let cut = s.openSeam != nil
        self.open = cut
        func angular(_ p: V3) -> Float {
            let angle = atan2f(p.x - s.center.x, p.z - s.center.y) - (s.openSeam ?? 0)
            let u = angle * (Float(width) / (2 * .pi))
            return u < 0 ? u + Float(width) : u
        }
        // Fit an open panel to the occupied arc on the far side of the cut.
        // Its two ends have distinct controls, even on a nearly closed coat.
        var low = Float(width), high: Float = 0
        if cut {
            for vertex in samples {
                let p = vertex.position, v = (s.pinY - p.y) / height
                guard v >= -0.5, v <= Float(spans) + 0.5, s.containsXZ(p) else { continue }
                let u = angular(p)
                low = min(low, u)
                high = max(high, u)
            }
        }
        func column(_ p: V3) -> Float {
            let u = angular(p)
            return cut ? saturate((u - low) / max(1e-6, high - low)) * Float(width - 1) : u
        }
        func next(_ i: Int) -> Int { i % width == width - 1 ? (cut ? i : i + 1 - width) : i + 1 }

        // Locate real skin samples in cylindrical coordinates. Fit to the
        // authored silhouette, including a scalloped or asymmetric bottom.
        var picks = Array(repeating: -1, count: Self.count)
        var error = Array(repeating: Float.infinity, count: Self.count)
        for (index, vertex) in samples.enumerated() {
            let p = vertex.position, v = (s.pinY - p.y) / height
            guard v >= -0.5, v <= Float(spans) + 0.5, s.containsXZ(p) else { continue }
            let u = column(p), x = u.rounded(), y = v.rounded()
            let i = min(spans, max(0, Int(y))) * width + Int(x) % width
            let distance = (u - x) * (u - x) + (v - y) * (v - y)
            if distance < error[i] { picks[i] = index; error[i] = distance }
        }
        // Fill sparse cells without crossing an authored opening.
        let occupied = picks.indices.filter { picks[$0] >= 0 }
        guard !occupied.isEmpty else { return nil }
        for i in picks.indices where picks[i] < 0 {
            func distance(_ j: Int) -> Int {
                let dx = abs(i % width - j % width), dy = i / width - j / width
                let wrapped = cut ? dx : min(dx, width - dx)
                return wrapped * wrapped + dy * dy
            }
            let nearest = occupied.min { distance($0) < distance($1) }!
            picks[i] = picks[nearest]
        }
        driver = s.parts[0]
        indices = picks
        rest = picks.map { samples[$0].position }

        var layers: [(Int, [Binding], RigRefinement?)] = []
        var hardware = [Int: (Binding, Mesh)]()
        for part in s.parts {
            var bindings = [Binding]()
            for (index, vertex) in model.parts[part].mesh.vertices.enumerated() {
                let p = vertex.position
                guard p.y < s.pinY, s.containsXZ(p) else { continue }
                // Continue across piping just below the hem, then taper to
                // zero within one cell. A shared material can include boots.
                let depth = (s.pinY - p.y) / height
                let weight = saturate(2 * (Float(spans + 1) - depth))
                guard weight > 0 else { continue }
                let u = column(p), v = min(Float(spans), depth)
                let row = min(spans - 1, Int(v))
                let left = row * width + Int(u) % width
                bindings.append(Binding(vertex: Int32(index), left: UInt16(left), right: UInt16(next(left)),
                                        u: u - floorf(u), v: v - Float(row), weight: weight))
            }
            if !bindings.isEmpty {
                if s.rigidParts.contains(part) {
                    let vertices = model.parts[part].mesh.vertices
                    let center = bindings.reduce(V3.zero) { $0 + vertices[Int($1.vertex)].position } / Float(bindings.count)
                    let mount = bindings.min {
                        length(vertices[Int($0.vertex)].position - center) < length(vertices[Int($1.vertex)].position - center)
                    }!
                    hardware[part] = (mount, model.parts[part].mesh)
                    bindings.removeAll()
                }
                layers.append((part, bindings, model.control?.refinements[part]))
            }
        }
        guard hardware.count == s.rigidParts.count else { return nil }
        rigid = hardware
        self.layers = layers

        var links = [Link]()
        func connect(_ a: Int, _ b: Int, _ strength: Float) {
            let weight = b < width ? strength : strength * 0.5
            links.append(Link(a: a, b: b, weightA: weight, weightB: strength - weight))
        }
        let bend = 0.05 + 0.37 * s.stiffness
        var faces = [SIMD3<Int32>]()
        for i in width..<Self.count {
            connect(i, i - width, 0.97)              // warp
            if next(i) != i { connect(i, next(i), 0.86) } // weft
            let prior = i % width == 0 ? i + width - 1 : i - 1
            if !cut || i % width > 0 { connect(i, prior - width, 0.32) }
            if next(i) != i {
                connect(i, next(i) - width, 0.32)
                let a = Int32(i - width), b = Int32(next(i) - width), c = Int32(i), d = Int32(next(i))
                faces.append(SIMD3(a, c, b))
                faces.append(SIMD3(b, c, d))
            }
            if i >= 2 * width { connect(i, i - 2 * width, bend) }
            if next(next(i)) != next(i) { connect(i, next(next(i)), bend) }
        }
        triangles = faces
        self.links = links
    }

    /// Separate non-neighbouring folds. Only the 120 cage samples enter the
    /// solve. UV duplicates, missing samples and the pinned edge cannot repel
    /// themselves. Distribute the correction across the free triangle corners.
    func separateFolds(_ p: inout [V3], previous: [V3], gap: Float, solve: WearableSolve? = nil) {
        let width = Self.columns
        func adjacent(_ i: Int, _ j: Int) -> Bool {
            let dx = abs(i % width - j % width)
            let near = (open ? dx : min(dx, width - dx)) <= 1 && abs(i / width - j / width) <= 1
            return near || indices[i] == indices[j]
        }
        if let solve {
            // Freeze the iteration's predicted geometry. Relative corner
            // travel catches twists that a mean face translation misses.
            let sheet = WearableSurface(origin: .zero, positions: p,
                                        travel: p.indices.map { p[$0] - previous[$0] },
                                        faces: triangles, padding: 0, friction: 1)
            let sweep = WearableSweep(sheet)
            for i in width..<p.count {
                guard let hit = sweep.touch(from: previous[i], to: p[i], skin: gap, solve: solve, excluding: { face in
                    adjacent(i, Int(face.x)) || adjacent(i, Int(face.y)) || adjacent(i, Int(face.z))
                }) else { continue }
                let face = triangles[hit.triangle]
                let a = Int(face.x), b = Int(face.y), c = Int(face.z)
                let w = hit.weights
                let free = V3(a < width ? 0 : w.x, b < width ? 0 : w.y, c < width ? 0 : w.z)
                let slip = fabricSlip(p[i] - previous[i] - hit.step, normal: hit.normal, limit: hit.friction * hit.depth)
                let push = (hit.normal * hit.depth - slip) / (1 + dot(free, free))
                p[i] += push
                p[a] -= push * free.x
                p[b] -= push * free.y
                p[c] -= push * free.z
                solve.report.fabric += 1
            }
            return
        }
        for face in triangles {
            let a = Int(face.x), b = Int(face.y), c = Int(face.z)
            let x = p[a], y = p[b], z = p[c]
            let normal = normalized(cross(y - x, z - x))
            guard normal != .zero else { continue }
            let drift = ((x - previous[a]) + (y - previous[b]) + (z - previous[c])) / 3
            let low = pointwiseMin(x, pointwiseMin(y, z)) - gap
            let high = pointwiseMax(x, pointwiseMax(y, z)) + gap
            for i in width..<p.count {
                let q = p[i], start = previous[i] + drift
                guard (pointwiseMax(q, start) - low).min() >= 0, (pointwiseMin(q, start) - high).max() <= 0,
                      !adjacent(i, a), !adjacent(i, b), !adjacent(i, c) else { continue }
                // Test the crossing point too. A fast fold can travel farther
                // than the entire contact thickness in a single prediction.
                let before = dot(start - x, normal), after = dot(q - x, normal)
                let at = before * after < 0 ? mix(start, q, before / (before - after)) : q
                let (weights, distance) = TriangleGrid.closest(at, x, y, z)
                guard distance <= gap else { continue }
                let old = previous[a] * weights.x + previous[b] * weights.y + previous[c] * weights.z
                let n = dot(previous[i] - old, normal) < 0 ? -normal : normal
                let depth = gap - dot(q - x, n)
                guard depth > 0 else { continue }
                let free = V3(a < width ? 0 : weights.x, b < width ? 0 : weights.y, c < width ? 0 : weights.z)
                let push = n * (depth / (1 + dot(free, free)))
                p[i] += push
                p[a] -= push * free.x
                p[b] -= push * free.y
                p[c] -= push * free.z
            }
        }
    }

    /// The controls inherit the same morphs, retargeting and skinning as the
    /// visible part. Simulation ticks never need to bake the full character.
    func sample(model: Model, pose: PoseSample?, retarget: Retarget?, source: Model?,
                settings: GarmentSettings) -> (anchors: [V3], capsules: [CollisionCapsule]) {
        guard let pose, let scene = model.scene,
              let local = try? model.pose(pose, binding: retarget, source: source),
              let anchors = try? scene.samplePositions(part: driver, indices: indices, local: local)
        else { return (rest, settings.capsules.map(\.rest)) }
        let capsules = settings.capsules.map { cap -> CollisionCapsule in
            guard let rig = scene.rig, var index = rig.byName[cap.joint] else { return cap.rest }
            let bind = rig.links[index].world
            guard let inverse = try? bind.linearInverse() else { return cap.rest }
            var world = GLTFAffine.identity
            while index >= 0 {
                let link = rig.links[index]
                world = local[link.node].transform.applied(to: world)
                index = link.parent
            }
            let delta = world.applied(to: inverse)
            let stretch = (length(delta.x) + length(delta.y) + length(delta.z)) / 3
            return CollisionCapsule(start: delta.point(cap.start - bind.t), end: delta.point(cap.end - bind.t),
                                    radius: cap.radius * stretch)
        }
        return (anchors, capsules)
    }
}
