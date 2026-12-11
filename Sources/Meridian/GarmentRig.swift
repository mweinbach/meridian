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

    static func left(_ i: Int) -> Int { i % columns == 0 ? i + columns - 1 : i - 1 }
    static func right(_ i: Int) -> Int { i % columns == columns - 1 ? i + 1 - columns : i + 1 }

    init?(model: Model, settings s: GarmentSettings) {
        guard s.valid(for: model) else { return nil }
        let width = Self.columns, spans = Self.spans
        // The cage follows the same authored anchors at every draw detail.
        let samples = (model.control?.parts ?? model.parts)[s.parts[0]].mesh.vertices
        let height = (s.pinY - s.hemY) / Float(spans)
        func column(_ p: V3) -> Float {
            let angle = atan2f(p.x - s.center.x, p.z - s.center.y)
            let u = angle * (Float(width) / (2 * .pi))
            return u < 0 ? u + Float(width) : u
        }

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
        // Low-poly garments can have empty cells. Measure around the closed
        // ring, so the cells on opposite sides of the angular seam are adjacent.
        let occupied = picks.indices.filter { picks[$0] >= 0 }
        for i in picks.indices where picks[i] < 0 {
            func distance(_ j: Int) -> Int {
                let dx = abs(i % width - j % width), dy = i / width - j / width
                let wrapped = min(dx, width - dx)
                return wrapped * wrapped + dy * dy
            }
            let nearest = occupied.min { distance($0) < distance($1) }!
            picks[i] = picks[nearest]
        }
        driver = s.parts[0]
        indices = picks
        rest = picks.map { samples[$0].position }

        var layers: [(Int, [Binding], RigRefinement?)] = []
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
                bindings.append(Binding(vertex: Int32(index), left: UInt16(left), right: UInt16(Self.right(left)),
                                        u: u - floorf(u), v: v - Float(row), weight: weight))
            }
            if !bindings.isEmpty { layers.append((part, bindings, model.control?.refinements[part])) }
        }
        self.layers = layers

        var links = [Link]()
        func connect(_ a: Int, _ b: Int, _ strength: Float) {
            let weight = b < width ? strength : strength * 0.5
            links.append(Link(a: a, b: b, weightA: weight, weightB: strength - weight))
        }
        let bend = 0.05 + 0.37 * s.stiffness
        for i in width..<Self.count {
            connect(i, i - width, 0.97)              // warp
            connect(i, Self.right(i), 0.86)          // weft
            connect(i, Self.left(i) - width, 0.32)   // bias
            connect(i, Self.right(i) - width, 0.32)
            if i >= 2 * width { connect(i, i - 2 * width, bend) }
            connect(i, Self.right(Self.right(i)), bend)
        }
        self.links = links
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
