import Foundation

/// Why a mesh cannot become a deformable.
public enum DeformableFault: Error, Equatable, Sendable {
    case noMesh, noTriangles, tooManyParticles(Int), open, pinOutOfRange(Int), pinnedTwice(Int)
    case missingTarget(String), missingJoint(String), notDynamic(String), ownTarget
    case settings, conflict(String)

    public var message: String {
        switch self {
        case .noMesh: return "A cloth or a soft body needs a single mesh: a built-in, an OBJ or a shape, not a model."
        case .noTriangles: return "The mesh has no triangle with an area."
        case .tooManyParticles(let n):
            if n > Deformable.maximumParticles {
                return "The mesh has \(n) distinct vertices. Reduce it to \(Deformable.maximumParticles) or fewer."
            }
            return "The mesh has \(n) distinct vertices; raise particleBudget to at least \(n) (maximum \(Deformable.maximumParticles)) or simplify the mesh."
        case .open: return "A soft body needs a closed mesh: every edge shared by exactly two triangles, enclosing a volume."
        case .pinOutOfRange(let i): return "Pin vertex \(i) is not a vertex of the mesh or a particle of the rope."
        case .pinnedTwice(let i): return "Vertex \(i) is pinned by more than one pin."
        case .missingTarget(let id): return "No entity named \(id) to pin to."
        case .missingJoint(let name): return "The pin's target has no joint named \(name)."
        case .notDynamic(let id): return "\(id) is not a dynamic body or a fixture on one, so nothing can be attached to it. Pin to it without attach."
        case .settings: return "A deformable setting is out of range, or belongs to another kind: volume, pressure, stiffness, shape compliance and soft-body damping are a soft body's; plasticity is for cloth and soft bodies; tearing is for cloth and ropes; and a path is a rope's."
        case .conflict(let what): return "A deformable is its own shape and motion, so the entity cannot also have \(what)."
        case .ownTarget: return "A deformable cannot be pinned to itself. Leave out the target to pin it in its own frame."
        }
    }

    /// The message as the reason of a `SceneError`, without its final full stop.
    var reason: String { message.hasSuffix(".") ? String(message.dropLast()) : message }
}

/// The rest shape of a deformable, compiled once per mesh, scale and
/// settings: particles, their masses, and the pairs that hold them together.
/// Order follows the mesh, so the same mesh always gives the same rig.
struct DeformableRig: Sendable {
    struct Link: Sendable {
        let a, b: Int32
        var rest: Double
    }
    let kind: Deformable.Kind
    let particleBudget: Int
    /// Rest places in the entity's axes at its world scale.
    let rest: [D3]
    let inverseMass: [Double]
    let mass: Double
    let stretch: [Link]
    let bend: [Link]
    /// Three particles per triangle. Empty for a rope.
    let triangles: [Int32]
    /// For each entry in `triangles` (per triangle), its source triangle index in `mesh.indices` (divided by 3).
    let sourceTriangles: [Int32]
    /// Undeformed area, summed edge length of a rope, and enclosed volume.
    let area, length, volume: Double
    /// Mass-weighted centre of the rest shape, for shape matching.
    let center: D3
    /// A typical edge, which sizes the cells of the self-collision grid.
    let spacing: Double
    /// For each vertex of the render mesh, its particle and the group of
    /// vertices it shares a normal with.
    let particleOf, normalGroup: [Int32]
    let groups: Int

    var count: Int { rest.count }

    /// Distinct positions of a mesh, in order of first use.
    static func weld(_ mesh: Mesh) -> (particles: [V3], particleOf: [Int32]) {
        var slot = [SIMD3<UInt32>: Int32](), particles = [V3](), map = [Int32]()
        map.reserveCapacity(mesh.vertices.count)
        for vertex in mesh.vertices {
            let p = vertex.position + V3.zero
            let key = SIMD3(p.x.bitPattern, p.y.bitPattern, p.z.bitPattern)
            if let found = slot[key] { map.append(found); continue }
            slot[key] = Int32(particles.count)
            map.append(Int32(particles.count))
            particles.append(p)
        }
        return (particles, map)
    }

    /// A cloth or a soft body from the triangles of a mesh.
    init(_ settings: Deformable, mesh: Mesh, scale: V3) throws(DeformableFault) {
        let (welded, map) = Self.weld(mesh)
        particleBudget = settings.resolvedParticleBudget
        guard welded.count <= particleBudget else { throw .tooManyParticles(welded.count) }
        let size = D3(scale)
        let rest = welded.map { D3($0) * size }
        var triangles = [Int32](), sourceTriangles = [Int32](), stretch = [Link](), bend = [Link]()
        var edges = [UInt64: (link: Int, corner: Int32, uses: Int)]()
        var share = [Double](repeating: 0, count: rest.count)
        var area = 0.0, volume = 0.0, closed = true
        let indices = mesh.indices
        for t in stride(from: 0, to: indices.count - 2, by: 3) {
            let i = map[Int(indices[t])], j = map[Int(indices[t + 1])], k = map[Int(indices[t + 2])]
            let a = rest[Int(i)], b = rest[Int(j)], c = rest[Int(k)]
            let doubled = (b - a).crossed(with: c - a).norm
            guard i != j, j != k, k != i, doubled > 0 else { continue }
            triangles += [i, j, k]
            sourceTriangles.append(Int32(t / 3))
            area += doubled * 0.5
            volume += (a * b.crossed(with: c)).sum() / 6
            for (corner, weight) in [(i, 1.0), (j, 1.0), (k, 1.0)] { share[Int(corner)] += weight * doubled / 6 }
            for (u, v, w) in [(i, j, k), (j, k, i), (k, i, j)] {
                let key = UInt64(min(u, v)) << 32 | UInt64(max(u, v))
                if var edge = edges[key] {
                    // The two far corners of the triangles on an edge resist the fold across it.
                    if edge.uses == 1, edge.corner != w {
                        bend.append(Link(a: edge.corner, b: w, rest: (rest[Int(edge.corner)] - rest[Int(w)]).norm))
                    }
                    edge.uses += 1
                    edges[key] = edge
                } else {
                    edges[key] = (stretch.count, w, 1)
                    stretch.append(Link(a: u, b: v, rest: (rest[Int(u)] - rest[Int(v)]).norm))
                }
            }
        }
        guard !triangles.isEmpty else { throw .noTriangles }
        for link in stretch where edges[UInt64(min(link.a, link.b)) << 32 | UInt64(max(link.a, link.b))]?.uses != 2 {
            closed = false
        }
        if settings.kind == .soft {
            guard closed, abs(volume) > 1e-12 else { throw .open }
            // Wound inward: turn the triangles so the enclosed volume counts as positive.
            if volume < 0 { for t in stride(from: 0, to: triangles.count, by: 3) { triangles.swapAt(t + 1, t + 2) } }
        }
        // Mass by the area around each particle. A soft body's mass is its volume's.
        let total = settings.kind == .soft ? settings.resolvedDensity * abs(volume) : settings.resolvedDensity * area
        let used = share.filter { $0 > 0 }, spare = used.isEmpty ? 1 : used.reduce(0, +) / Double(used.count)
        let weights = share.map { $0 > 0 ? $0 : spare }, sum = weights.reduce(0, +)
        var inverse = [Double](), center = D3.zero
        inverse.reserveCapacity(rest.count)
        for (i, weight) in weights.enumerated() {
            let mass = max(1e-9, total * weight / sum)
            inverse.append(1 / mass)
            center += rest[i] * (weight / sum)
        }
        // Vertices at one place with one rest normal are a seam, not a
        // crease: they stay one point and take one normal.
        var groupOf = [SIMD4<Int32>: Int32](), groups = [Int32]()
        groups.reserveCapacity(map.count)
        for (v, vertex) in mesh.vertices.enumerated() {
            let n = vertex.normal * 64
            let key = SIMD4(map[v], Int32(n.x.rounded()), Int32(n.y.rounded()), Int32(n.z.rounded()))
            if let found = groupOf[key] { groups.append(found); continue }
            groupOf[key] = Int32(groupOf.count)
            groups.append(Int32(groupOf.count - 1))
        }
        kind = settings.kind
        self.rest = rest
        inverseMass = inverse
        mass = total
        self.stretch = stretch
        self.bend = bend
        self.triangles = triangles
        self.sourceTriangles = sourceTriangles
        self.area = area
        length = stretch.reduce(0) { $0 + $1.rest }
        self.volume = abs(volume)
        self.center = center
        spacing = length / Double(max(1, stretch.count))
        particleOf = map
        normalGroup = groups
        self.groups = groupOf.count
    }

    /// A rope: particles evenly along the path, each tied to the next and,
    /// to resist bending, to the one after.
    init(rope settings: Deformable, path: DeformableRope, scale: V3) {
        particleBudget = path.segments + 1
        let size = D3(scale), corners = path.points.map { $0 * size }
        var lengths = [0.0]
        for (a, b) in zip(corners, corners.dropFirst()) { lengths.append(lengths.last! + (b - a).norm) }
        let total = lengths.last!, n = path.segments
        var rest = [D3](), leg = 0
        for i in 0...n {
            let along = total * Double(i) / Double(n)
            while leg < corners.count - 2, along > lengths[leg + 1] { leg += 1 }
            let span = lengths[leg + 1] - lengths[leg]
            rest.append(corners[leg] + (corners[leg + 1] - corners[leg]) * (span > 0 ? (along - lengths[leg]) / span : 0))
        }
        // A rope longer than its path keeps the longer rest length and sags.
        let stretched = max(1, (path.length ?? path.pathLength) / path.pathLength)
        let step = total * stretched / Double(n), unit = settings.resolvedDensity * step
        kind = .rope
        self.rest = rest
        inverseMass = (0...n).map { 1 / max(1e-9, unit * ($0 == 0 || $0 == n ? 0.5 : 1)) }
        mass = unit * Double(n)
        stretch = (0..<n).map { Link(a: Int32($0), b: Int32($0 + 1), rest: step) }
        bend = n < 2 ? [] : (0..<n - 1).map { Link(a: Int32($0), b: Int32($0 + 2), rest: 2 * step) }
        triangles = []
        sourceTriangles = []
        area = 0
        length = step * Double(n)
        volume = 0
        center = rest.reduce(.zero, +) / Double(rest.count)
        spacing = step
        particleOf = []
        normalGroup = []
        groups = 0
    }

    /// The particle a pin's vertex names: a mesh vertex, or a rope particle.
    func particle(ofVertex vertex: Int) -> Int? {
        if kind == .rope { return vertex < count ? vertex : nil }
        return vertex < particleOf.count ? Int(particleOf[vertex]) : nil
    }
}
