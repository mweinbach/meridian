import Foundation

/// Options of a collider beyond its kind. Saved inside the body only when
/// one is set, so a box or a sphere writes nothing new.
public struct ColliderSettings: Codable, Sendable, Hashable {
    public enum Axis: String, Codable, Sendable, CaseIterable {
        case x, y, z
        var index: Int { self == .x ? 0 : (self == .y ? 1 : 2) }
    }
    /// Maximum fractional volume mismatch for a closed concave solid.
    public enum Quality: String, Codable, Sendable, CaseIterable {
        case coarse, balanced, fine

        public var tolerance: Double {
            switch self {
            case .coarse: 0.20
            case .balanced: 0.08
            case .fine: 0.02
            }
        }
    }
    /// Long axis of a capsule or a cylinder in the entity's own frame. Y when omitted.
    public var axis: Axis?
    /// Most vertices a convex hull may keep, for a hull and for each part of a decomposition.
    public var vertices: Int?
    /// Most convex parts a decomposition may produce.
    public var parts: Int?
    /// A triangle mesh that also collides from behind its faces.
    public var twoSided: Bool?
    /// Required fit of a concave solid. Balanced when omitted.
    public var quality: Quality?

    public static let vertexBudget = 4...64, partBudget = 1...32
    public static let defaultVertices = 32, defaultParts = 8
    public static let solidVertices = 64, solidParts = 16

    public init(axis: Axis? = nil, vertices: Int? = nil, parts: Int? = nil, twoSided: Bool? = nil, quality: Quality? = nil) {
        self.axis = axis
        self.vertices = vertices
        self.parts = parts
        self.twoSided = twoSided
        self.quality = quality
    }

    public var isEmpty: Bool { axis == nil && vertices == nil && parts == nil && twoSided == nil && quality == nil }

    /// Every option belongs to particular shapes. One that the shape would
    /// ignore is rejected, so a typo cannot silently do nothing.
    public func valid(for shape: Body.Shape?) -> Bool { fault(for: shape) == nil }

    /// The first option the shape cannot use, in words, or nil.
    func fault(for shape: Body.Shape?) -> String? {
        let round = shape == .capsule || shape == .cylinder
        let convex = shape == .hull || shape == .decomposed || shape == .concave
        if axis != nil && !round { return "colliderAxis applies only to a capsule or a cylinder collider" }
        if let vertices {
            guard convex else { return "hullVertices applies only to a hull, decomposed or concave collider" }
            guard Self.vertexBudget.contains(vertices) else { return "hullVertices must be \(Self.vertexBudget)" }
        }
        if let parts {
            guard shape == .decomposed || shape == .concave else { return "colliderParts applies only to a decomposed or concave collider" }
            guard Self.partBudget.contains(parts) else { return "colliderParts must be \(Self.partBudget)" }
        }
        if twoSided != nil && shape != .mesh { return "twoSided applies only to a mesh collider" }
        if quality != nil && shape != .concave { return "colliderQuality applies only to a concave collider" }
        return nil
    }
}

extension Body.Shape {
    /// Built from the entity's mesh and cached, not derived from its scale alone.
    public var needsMesh: Bool { self == .hull || self == .mesh || self == .decomposed || self == .concave }
}

/// Collision geometry other than a box or a sphere, in the frame of its
/// rigid body. A dynamic hull's frame is its centre of mass and principal
/// axes, so the solver's diagonal inertia stays exact; `center` and `tilt`
/// say where the entity's own frame sits in it.
struct ColliderShape: Sendable {
    enum Form: Sendable {
        /// `half` is half the length of the core segment, without the caps.
        case capsule(axis: Int, half: Double, radius: Double)
        case cylinder(axis: Int, half: Double, radius: Double)
        case hull(ConvexHull)
        case compound([ConvexHull])
        case mesh(TriangleMesh)
    }
    let form: Form
    /// A box about the body origin that contains the shape, in body axes.
    let half: D3
    /// Centre of mass in the entity's scaled axes.
    let center: D3
    /// The body's axes expressed in the entity's: body rotation is the
    /// entity's times this. Nil when they agree.
    let tilt: Quaternion?
    /// Squared radii of gyration about the body axes: I = m k².
    let gyration: D3
    let volume: Double
    /// For a fitted solid the swept feature is a wall, which can be far
    /// thinner than the bounds measured across the opening.
    let wallHalfWidth: Double?

    init(form: Form, half: D3, center: D3 = .zero, tilt: Quaternion? = nil, gyration: D3, volume: Double,
         wallHalfWidth: Double? = nil) {
        self.form = form
        self.half = half
        self.center = center
        self.tilt = tilt
        self.gyration = gyration
        self.volume = volume
        self.wallHalfWidth = wallHalfWidth
    }

    /// A capsule or a cylinder follows from the entity's scale: its length
    /// along the axis and the smaller of the other two as its diameter.
    init?(primitive entity: Entity) {
        guard let body = entity.body, body.shape == .capsule || body.shape == .cylinder else { return nil }
        let size = D3(entity.scale), axis = body.collider?.axis?.index ?? 1
        let radius = min(size[(axis + 1) % 3], size[(axis + 2) % 3]) * 0.5
        var half = D3(repeating: radius), k = D3.zero
        let r2 = radius * radius
        if body.shape == .capsule {
            let h = max(0, size[axis] * 0.5 - radius)
            half[axis] = h + radius
            // A cylinder of length 2h and two hemispheres, each about the
            // capsule's centre: 83/320 m r² about its own centroid, which
            // sits 3r/8 beyond the end of the cylinder.
            let tube = 2 * h * r2, caps = 4.0 / 3 * radius * r2, total = tube + caps
            let along = (tube * r2 / 2 + caps * 0.4 * r2) / total
            let across = (tube * (3 * r2 + 4 * h * h) / 12 + caps * (0.4 * r2 + h * h + 0.75 * h * radius)) / total
            k = D3(repeating: across)
            k[axis] = along
            self.init(form: .capsule(axis: axis, half: h, radius: radius), half: half, gyration: k, volume: .pi * total)
        } else {
            let h = size[axis] * 0.5
            half[axis] = h
            k = D3(repeating: (3 * r2 + 4 * h * h) / 12)
            k[axis] = r2 / 2
            self.init(form: .cylinder(axis: axis, half: h, radius: radius), half: half, gyration: k,
                      volume: .pi * r2 * 2 * h)
        }
    }

    /// Rounding kept between a cylinder's exact core and its surface. Flat
    /// faces and the side stay exact; only the rim is eased by this much, and
    /// a resting cylinder is then always a measurable distance from its
    /// support, where the closest points give a smooth rolling normal.
    static func rim(_ half: Double, _ radius: Double) -> Double { min(0.01, 0.1 * min(half, radius)) }
}

/// A convex polyhedron in its body frame: vertices for support queries and
/// polygonal faces for clipping. Coplanar triangles of the source are merged,
/// so a face of a box-like hull is one quadrilateral with four contact points.
final class ConvexHull: Sendable {
    struct Face: Sendable {
        let normal: D3
        let offset: Double
        /// Run of `loops` naming the corners counter-clockwise from outside.
        let first, count: Int
    }
    let vertices: [D3]
    let faces: [Face]
    let loops: [Int32]
    let low, high: D3
    let volume: Double

    init(vertices: [D3], faces: [Face], loops: [Int32], volume: Double) {
        self.vertices = vertices
        self.faces = faces
        self.loops = loops
        self.volume = volume
        var lo = vertices.first ?? .zero, hi = lo
        for v in vertices {
            lo = pointwiseMin(lo, v)
            hi = pointwiseMax(hi, v)
        }
        low = lo
        high = hi
    }

    /// Farthest vertex along a direction in the hull's frame. With at most
    /// sixty-four vertices a scan beats a hill climb and has no state.
    func support(_ direction: D3) -> D3 {
        var best = vertices[0], reach = (best * direction).sum()
        for v in vertices.dropFirst() {
            let d = (v * direction).sum()
            if d > reach { reach = d; best = v }
        }
        return best
    }

    func face(toward direction: D3) -> Int {
        var best = 0, reach = -Double.infinity
        for (i, face) in faces.enumerated() {
            let d = (face.normal * direction).sum()
            if d > reach { reach = d; best = i }
        }
        return best
    }

    /// The same solid seen from a frame at `center` turned by `tilt`.
    func moved(center: D3, tilt: Quaternion?) -> ConvexHull {
        guard center != .zero || tilt != nil else { return self }
        let back = tilt?.conjugate
        func point(_ v: D3) -> D3 { back.map { $0.rotate(v - center) } ?? v - center }
        func direction(_ v: D3) -> D3 { back.map { $0.rotate(v) } ?? v }
        let moved = vertices.map(point)
        return ConvexHull(vertices: moved, faces: faces.map {
            Face(normal: direction($0.normal), offset: $0.offset - ($0.normal * center).sum(), first: $0.first, count: $0.count)
        }, loops: loops, volume: volume)
    }
}

/// What a collider built from a mesh kept of it. Lengths are metres in the
/// entity's scaled axes and volumes cubic metres.
public struct ColliderReport: Codable, Sendable, Equatable {
    public struct Fit: Codable, Sendable, Equatable {
        public var quality: ColliderSettings.Quality
        public var partBudget, vertexBudget: Int
        /// Sum of convex part volumes and the permitted fractional mismatch
        /// from the source. The mass properties use the closed source.
        public var collisionVolume, excessLimit: Double
        /// Deepest sampled point of the source surface inside a piece.
        public var depth, depthLimit: Double
        /// Maximum permitted shortfall of the vertex-limited hulls, in metres.
        public var errorLimit: Double
    }
    public var fit: Fit?
    public struct Part: Codable, Sendable, Equatable {
        public var vertices, faces: Int
        public var volume: Double
    }
    public var shape: Body.Shape
    /// Distinct positions and triangles of the source mesh.
    public var sourceVertices, sourceTriangles: Int
    /// Hull or decomposition: the convex pieces. Mesh: nil.
    public var parts: [Part]?
    /// Mesh: triangles kept after dropping degenerate ones, and how many of
    /// their edges can be struck. The rest lie inside a flat or concave run.
    public var triangles, activeEdges: Int?
    public var volume: Double
    /// Volume enclosed by the source when it is a closed surface.
    public var sourceVolume: Double?
    /// Collision volume over source volume, minus one. A hull of a convex
    /// mesh is near zero; of a concave one it is the space filled in.
    public var excess: Double?
    /// Hull: farthest any source vertex lies outside the hull, which is
    /// nonzero only when the vertex budget stopped it early.
    public var error: Double?
    public var centerOfMass: D3
    /// Principal moments per kilogram, m².
    public var gyration: D3
    public var low, high: D3
}
