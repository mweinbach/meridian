import Foundation

/// An authored, model-local groom. Each root-to-tip curve describes a lock of
/// hair. The eight atlas columns run from dense locks to individual wisps.
/// Position this asset in bind space and attach it to the character's head.
public struct HairGroom: Codable, Equatable, Sendable {
    public struct Guide: Codable, Equatable, Sendable {
        public var points: [V3]
        public var width: Float
        public var column: Int?
        /// Fraction of arc length held in the hairstyle. The rest is free.
        public var pinned: Float?
        /// A value of zero keeps the entire curve fixed to the head.
        public var response: Float?
        public var roll, twist, taper: Float?
        /// Override the radial origin for a bun, braid or separate hair mass.
        public var origin: V3?

        public init(points: [V3], width: Float, column: Int? = nil, pinned: Float? = nil,
                    response: Float? = nil, roll: Float? = nil, twist: Float? = nil,
                    taper: Float? = nil, origin: V3? = nil) {
            self.points = points
            self.width = width
            self.column = column
            self.pinned = pinned
            self.response = response
            self.roll = roll
            self.twist = twist
            self.taper = taper
            self.origin = origin
        }

        var mobile: Bool { (response ?? 0.45) > 0 && (pinned ?? 0) < 1 }
    }

    public var origin: V3
    public var guides: [Guide]
    /// Optional asset key of the surface mesh the guide roots sit on. Omitted when nil.
    public var surface: String?

    public init(origin: V3 = .zero, guides: [Guide], surface: String? = nil) {
        self.origin = origin
        self.guides = guides
        self.surface = surface
    }

    public func build() throws -> Mesh { try BoundGroom(self).full.mesh }

    public func validate() throws {
        guard length(origin) <= 1e4, (1...4096).contains(guides.count),
              guides.reduce(0, { $0 + $1.points.count }) <= 131072 else {
            throw ModelingError("Expected 1...4096 hair guides with at most 131072 total control points")
        }
        for (i, g) in guides.enumerated() {
            guard (2...96).contains(g.points.count), (0.00001...100).contains(g.width),
                  (0..<8).contains(g.column ?? 0), (0...1).contains(g.pinned ?? 0),
                  (0...1).contains(g.response ?? 0.45), (0...1).contains(g.taper ?? 0.72),
                  abs(g.roll ?? 0) <= 1e4, abs(g.twist ?? 0) <= 1e4,
                  length(g.origin ?? origin) <= 1e4, g.points.allSatisfy({ length($0) <= 1e4 }),
                  zip(g.points, g.points.dropFirst()).allSatisfy({ length($0 - $1) > 1e-7 }) else {
                throw ModelingError("Invalid hair guide \(i). Use distinct successive points, a positive width and normalized dynamics.")
            }
        }
    }
}

/// Both round fibers and atlas ribbons use the same fixed-rate length solver.
/// Only the mobile parts of a groom allocate particles or enter that solver.
struct HairBinding: Sendable {
    struct Flex: Sendable {
        let response, radius: Float
    }
    let points: [V3]
    let lengths: [Float]
    let anchorHeight, radius: Float
    let locks: [Flex]?
}

private struct StrandPath {
    let points: [V3]
    let distances: [Float]
    let meters: Float

    init(_ guide: HairGroom.Guide) {
        points = guide.points
        var distances: [Float] = [0]
        for i in 1..<points.count { distances.append(distances[i - 1] + length(points[i] - points[i - 1])) }
        let total = distances[distances.count - 1]
        meters = total
        self.distances = distances.map { $0 / total }
    }

    // Hermite tangents are in normalized arc-length space, so a short
    // segment can meet a long one without a sudden change in direction.
    func sample(_ fraction: Float) -> V3 {
        if fraction <= 0 { return points[0] }
        if fraction >= 1 { return points[points.count - 1] }
        let i = (distances.firstIndex { $0 > fraction } ?? distances.count - 1) - 1
        let h = distances[i + 1] - distances[i], t = (fraction - distances[i]) / h
        let a = max(0, i - 1), b = min(points.count - 1, i + 2)
        let m = (points[i + 1] - points[a]) * (h / (distances[i + 1] - distances[a]))
        let n = (points[b] - points[i]) * (h / (distances[b] - distances[i]))
        return mix(points[i], points[i + 1], t*t*(3 - 2*t)) + t*(1 - t) * (m * (1-t) - n*t)
    }
}

struct BoundGroom: Sendable {
    let source: HairGroom
    let binding: HairBinding
    let full: RibbonGeometry

    init(_ source: HairGroom) throws {
        try source.validate()
        self.source = source
        var points: [V3] = [], lengths: [Float] = [], locks: [HairBinding.Flex] = []
        for g in source.guides where g.mobile {
            let path = StrandPath(g), start = g.pinned ?? 0
            for j in 0...GroomRig.spans {
                let point = path.sample(start + (1 - start) * Float(j) / Float(GroomRig.spans))
                let d = j == 0 ? 0 : length(point - points.last!)
                guard j == 0 || d > 1e-8 else { throw ModelingError("Free length is too short or doubles back onto itself") }
                lengths.append(d)
                points.append(point)
            }
            locks.append(.init(response: g.response ?? 0.45, radius: g.width * 0.17))
        }
        binding = HairBinding(points: points, lengths: lengths, anchorHeight: 0, radius: 0, locks: locks)
        full = RibbonGeometry(source, detail: 2)
    }
}

/// The highest level is a set of curved strips with a shallow crown. A
/// distance change can simplify the strips without changing the simulation.
struct RibbonGeometry: Sendable {
    struct Row: Sendable {
        let first, particle: Int
        let fraction: Float
    }
    let mesh: Mesh
    let rows: [Row]
    let columns: Int

    init(_ groom: HairGroom, detail: Int) {
        let columns = detail == 2 ? 3 : 2
        let fine = groom.guides.allSatisfy { $0.width <= 0.001 }
        self.columns = columns
        let count = groom.guides.reduce(0) { $0 + $1.points.count }
        var mesh = MeshBuilder(vertices: count * columns, triangles: count * (columns - 1) * 2)
        var rows: [Row] = [], dynamic = 0
        for (index, g) in groom.guides.enumerated() {
            let lock = dynamic
            if g.mobile { dynamic += 1 }
            let column = g.column ?? (index % 4)
            if detail == 0 && column >= 6 && !mesh.vertices.isEmpty { continue }
            let path = StrandPath(g)
            let span = fine ? Vertex.encodedRepeat(path.meters / 0.992) : 0
            let spans = max(3, (g.points.count - 1) * [1, 2, 4][detail] / 3)
            let centers = (0...spans).map { path.sample(Float($0) / Float(spans)) }
            let origin = g.origin ?? groom.origin
            let pin = g.pinned ?? 0
            var previous = V3.zero
            for i in 0...spans {
                let t = Float(i) / Float(spans), point = centers[i]
                var tangent = normalized(centers[min(i + 1, spans)] - centers[max(0, i - 1)])
                if tangent == .zero { tangent = V3(0, -1, 0) }
                var axis = cross(tangent, point - origin)
                let transported = previous - tangent * dot(tangent, previous)
                if length(axis) < 1e-6 { axis = length(transported) > 1e-6 ? transported : RayFrame(tangent).x }
                axis = normalized(axis)
                if dot(axis, transported) < 0 { axis = -axis }
                if i > 0 { axis = normalized(mix(axis, transported, 0.48)) }
                previous = axis
                let angle = (g.roll ?? 0) + t * (g.twist ?? 0)
                let side = axis * cosf(angle) + cross(tangent, axis) * sinf(angle)
                let normal = normalized(cross(side, tangent))
                let root = saturate(t * 11)
                let spread = 0.27 + 0.73 * root * root * (3 - 2 * root)
                let radius = g.width * 0.5 * spread * (1 - (g.taper ?? 0.72) * t * t * t)
                let first = mesh.vertices.count
                if g.mobile && t > pin {
                    let p = (t - pin) / (1 - pin) * Float(GroomRig.spans)
                    let k = min(Int(p), GroomRig.spans - 1)
                    rows.append(Row(first: first, particle: lock * GroomRig.knots + k, fraction: p - Float(k)))
                }
                for c in 0..<columns {
                    let u = Float(c) / Float(columns - 1), x = u * 2 - 1
                    let pos = point + side * (radius * x) + normal * (radius * 0.2 * (1 - x*x))
                    let n = normalized(normal + side * (0.4 * x))
                    let uv = V2((Float(column) + 0.008 + 0.984 * u) / 8, 0.996 - t * 0.992)
                    var vertex = Vertex(position: pos, normal: n, uv: uv)
                    vertex.strandRepeat = span
                    mesh.vertices.append(vertex)
                    if i > 0 && c > 0 {
                        let j = UInt32(first + c), a = j - UInt32(columns)
                        mesh.quad(a - 1, a, j, j - 1)
                    }
                }
            }
        }
        self.mesh = Mesh(vertices: mesh.vertices, indices: mesh.indices, strandColumns: fine ? columns : 0)
        self.rows = rows
    }

    func deform(_ motion: HairMotion, binding: HairBinding, wetness: Float) -> Mesh {
        guard let particles = motion.particles, !rows.isEmpty else { return mesh }
        var vertices = mesh.vertices
        for row in rows {
            let i = row.particle, t = row.fraction
            let a = binding.points[i], b = binding.points[i + 1]
            let p = particles[i].point, q = particles[i + 1].point
            let rest = mix(a, b, t), now = mix(p, q, t)
            let old = normalized(b - a), next = normalized(q - p)
            let axis = cross(old, next)
            let denom = max(1e-5, 1 + dot(old, next))
            func turn(_ v: V3) -> V3 {
                let d = cross(axis, v)
                return v + d + cross(axis, d) / denom
            }
            let middle = (vertices[row.first].position + vertices[row.first + columns - 1].position) * 0.5
            let clump = wetness * 0.23 * (Float(i % GroomRig.knots) + t) / Float(GroomRig.spans)
            for k in row.first..<(row.first + columns) {
                let offset = mix(vertices[k].position, middle, clump) - rest
                vertices[k].position = now + turn(offset)
                vertices[k].normal = normalized(turn(vertices[k].normal))
            }
        }
        return Mesh(deforming: mesh, vertices: vertices)
    }
}
