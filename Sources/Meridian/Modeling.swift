import Foundation

public struct ModelingError: LocalizedError, CustomStringConvertible, Sendable {
    public let description: String
    public var errorDescription: String? { description }

    init(_ message: String) { description = message }
}

/// A local-space, Y-up mesh recipe. Dimensions are meters (0.0001...1,000,000).
/// Primitives are centered on the origin. `radius` is the XZ radius or half-width;
/// `height` is the total Y span, including both poles of a capsule. A plane is
/// horizontal, with `height` as its Z depth. Sphere and torus ignore `height`.
/// For a torus, `radius` measures to the tube centerline. `thickness` controls
/// the torus minor radius, tube wall thickness or rounded box fillet radius.
///
/// `extrude` takes a simple XZ polygon of either winding, optionally closed,
/// and adds flat caps at ±height/2. `lathe` revolves an open (radius, Y) contour
/// about Y, from bottom to top, automatically capping nonzero endpoints. Only
/// endpoints can touch the axis. Profiles are literal coordinates (not scaled
/// by radius or recentered) and may contain up to 1024 points.
/// A sweep follows a 3D polyline in meters. Repeat the first point to close
/// the loop. Supply one radius at each point to vary the cross section.
///
/// `hair` grows `segments` locks of seven fibers each from a radius-sized XZ
/// disk at -height/2, toward +Y. `thickness` is a lock's root diameter. Up to
/// eight optional XZ offsets in meters steer the groom as Bézier control points
/// after an implicit (0, 0) root; the last point is the nominal tip offset.
///
/// Optional `edits` run a polygon modeling stack over the built shape (see
/// `PolyEdit`); kind `mesh` starts the stack from the mesh, model or other
/// shape named by `source` instead, and kind `polygons` from `base`, the
/// polygons an applied stack left behind. Edited shapes render with
/// `smoothing` radians as the auto-smooth angle (default 30°).
public struct ShapeRecipe: Codable, Sendable, Equatable {
    public static let kinds = ["box", "roundedBox", "sphere", "cylinder", "cone", "torus", "plane",
                               "capsule", "tube", "extrude", "lathe", "sweep", "hair", "curve", "text", "loft", "skin", "sketch"]

    public var kind: String
    public var radius, height, thickness: Float
    /// Angular steps around Y, cells per plane axis or hair locks (3...512).
    public var segments: Int
    public var profile: [V2]
    public var spine: [V3]?
    public var radii: [Float]?
    public var edits: [PolyEdit]?
    public var source: String?
    public var smoothing: Float?
    /// Kind `mesh` with a model `source`: the part to start from, by index or material name.
    public var sourcePart: ModelPartReference?
    /// Keep the entire imported model while editing one of its primitives.
    public var preserveModel: Bool?
    /// Model parts to chart in a derived copy, without modifying the imported file.
    public var unwrapParts: [Int]?
    public var unwrapOptions: MeshUnwrapOptions?
    /// Kind `polygons`: the starting polygon mesh, with every attribute it carries.
    public var base: PolyMesh?
    /// Kinds `curve`, `text` and `loft`: what to generate (see Docs/Curves.md).
    public var curve: CurveShape?
    public var text: TextShape?
    public var loft: LoftShape?
    /// Kind `skin`: the points, radii and links the cage wraps.
    public var skin: SkinGraph?
    /// Kind `geometry`: local procedural network evaluated before the polygon stack.
    public var geometry: GeometryGraph?
    /// Kind `sketch`: plane, driving dimensions and solid feature before the polygon stack.
    public var sketch: SolidSketch?
    /// Another asset whose surface the polygons are drawn on (see `RetopologyTarget`).
    public var retopology: RetopologyTarget?

    public init(kind: String, radius: Float = 0.5, height: Float = 1, thickness: Float = 0.1,
                segments: Int = 32, profile: [V2] = [], spine: [V3]? = nil, radii: [Float]? = nil,
                edits: [PolyEdit]? = nil, source: String? = nil, smoothing: Float? = nil) {
        self.kind = kind
        self.radius = radius
        self.height = height
        self.thickness = thickness
        self.segments = segments
        self.profile = profile
        self.spine = spine
        self.radii = radii
        self.edits = edits
        self.source = source
        self.smoothing = smoothing
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(kind: try c.decode(String.self, forKey: .kind))
        radius = try c.decodeIfPresent(Float.self, forKey: .radius) ?? radius
        height = try c.decodeIfPresent(Float.self, forKey: .height) ?? height
        thickness = try c.decodeIfPresent(Float.self, forKey: .thickness) ?? thickness
        segments = try c.decodeIfPresent(Int.self, forKey: .segments) ?? segments
        profile = try c.decodeIfPresent([V2].self, forKey: .profile) ?? profile
        spine = try c.decodeIfPresent([V3].self, forKey: .spine)
        radii = try c.decodeIfPresent([Float].self, forKey: .radii)
        edits = try c.decodeIfPresent([PolyEdit].self, forKey: .edits)
        source = try c.decodeIfPresent(String.self, forKey: .source)
        smoothing = try c.decodeIfPresent(Float.self, forKey: .smoothing)
        sourcePart = try c.decodeIfPresent(ModelPartReference.self, forKey: .sourcePart)
        preserveModel = try c.decodeIfPresent(Bool.self, forKey: .preserveModel)
        unwrapParts = try c.decodeIfPresent([Int].self, forKey: .unwrapParts)
        unwrapOptions = try c.decodeIfPresent(MeshUnwrapOptions.self, forKey: .unwrapOptions)
        base = try c.decodeIfPresent(PolyMesh.self, forKey: .base)
        curve = try c.decodeIfPresent(CurveShape.self, forKey: .curve)
        text = try c.decodeIfPresent(TextShape.self, forKey: .text)
        loft = try c.decodeIfPresent(LoftShape.self, forKey: .loft)
        skin = try c.decodeIfPresent(SkinGraph.self, forKey: .skin)
        geometry = try c.decodeIfPresent(GeometryGraph.self, forKey: .geometry)
        sketch = try c.decodeIfPresent(SolidSketch.self, forKey: .sketch)
        retopology = try c.decodeIfPresent(RetopologyTarget.self, forKey: .retopology)
    }

    /// Whether the shape builds through polygons and the stack, rather than as a plain primitive.
    public var isPolygonal: Bool {
        edits != nil || source != nil || sourcePart != nil || smoothing != nil || kind == "mesh" || kind == "polygons"
            || isGenerated || kind == "skin" || skin != nil || retopology != nil || kind == "geometry" || geometry != nil
            || kind == "sketch" || sketch != nil
    }

    /// Generates outward-facing triangles, unit normals, and top-origin UVs.
    /// A `mesh` recipe needs its `source` mesh.
    public func build(source base: Mesh? = nil, inputs: PolyModifierInputs = .init()) throws -> Mesh {
        try build(start: base.map(ShapeStart.mesh), inputs: inputs)
    }

    func build(start: ShapeStart?, inputs: PolyModifierInputs) throws -> Mesh {
        guard isPolygonal else { return try primitive() }
        let mesh = try polygons(start: start, inputs: inputs).mesh(smoothingAngle: smoothing ?? .pi / 6)
        if sketch != nil { try mesh.checkWatertight() }
        return mesh
    }

    func primitive() throws -> Mesh {
        let sizes: ClosedRange<Float> = 0.0001...1_000_000
        guard sizes.contains(radius), sizes.contains(height), sizes.contains(thickness) else {
            throw ModelingError("Dimensions must be between 0.0001 and 1000000 meters")
        }
        guard (3...512).contains(segments) else { throw ModelingError("Expected 3...512 segments") }
        guard profile.count <= 1024,
              profile.allSatisfy({ abs($0.x) <= sizes.upperBound && abs($0.y) <= sizes.upperBound }) else {
            throw ModelingError("Expected at most 1024 points within ±1000000 meters")
        }
        switch kind {
        case "box":
            return Mesh.cube().applyingTransform(scale: V3(2 * radius, height, 2 * radius), pitch: 0, roll: 0)
        case "roundedBox": return try roundedBox()
        case "plane": return plane()
        case "extrude": return try extrude()
        case "lathe": return try lathe()
        case "sweep": return try sweep()
        case "hair": return try hair()
        case "sphere", "capsule": return try capsule()
        case "torus": return try torus()
        case "cylinder", "cone", "tube": return try cylinder()
        default: throw ModelingError("Unknown shape: \(kind)")
        }
    }

    private func plane() -> Mesh {
        var mesh = MeshBuilder(vertices: (segments + 1) * (segments + 1), triangles: segments * segments * 2)
        for row in 0...segments {
            let v = Float(row) / Float(segments)
            for column in 0...segments {
                let u = Float(column) / Float(segments)
                let p = V3((2 * u - 1) * radius, 0, (v - 0.5) * height)
                mesh.vertices.append(Vertex(position: p, normal: V3(0, 1, 0), uv: V2(u, v)))
                if row > 0 && column > 0 {
                    let i = UInt32(mesh.vertices.count - 1), previous = i - UInt32(segments + 1)
                    mesh.quad(previous - 1, i - 1, i, previous)
                }
            }
        }
        return mesh.build()
    }

    // Project six face charts onto the Minkowski sum of an inset box and a sphere.
    // Spend subdivisions only on the bevels; the flat centers remain two triangles.
    private func roundedBox() throws -> Mesh {
        let extent = V3(radius, height / 2, radius), inner = extent - thickness
        let steps = (segments + 7) / 8
        guard min(inner.x, inner.y) > 0, thickness / Float(steps) > max(extent.x, extent.y).ulp else {
            throw ModelingError("Bevel must be resolvable and smaller than each box half-extent")
        }
        let side = 2 * (steps + 1)
        var mesh = MeshBuilder(vertices: side * side * 6, triangles: (side - 1) * (side - 1) * 12)
        func coordinate(_ i: Int, _ half: Float) -> Float {
            let j = min(i, side - 1 - i)
            let magnitude = half - thickness * (Float(j) / Float(steps))
            return i <= steps ? -magnitude : magnitude
        }
        let x = V3(1, 0, 0), y = V3(0, 1, 0), z = V3(0, 0, 1)
        for (right, up) in [(x, y), (-x, y), (-z, y), (z, y), (x, -z), (x, z)] {
            let center = cross(right, up) * extent
            let w = abs(dot(right, extent)), h = abs(dot(up, extent))
            for row in 0..<side {
                let v = coordinate(row, h)
                for column in 0..<side {
                    let u = coordinate(column, w)
                    let p = center + right * u + up * v
                    var nearest = p
                    for axis in 0..<3 { nearest[axis] = min(inner[axis], max(-inner[axis], p[axis])) }
                    let normal = normalized(p - nearest)
                    let uv = V2(0.5 + u / (2 * w), 0.5 - v / (2 * h))
                    mesh.vertices.append(Vertex(position: nearest + normal * thickness, normal: normal, uv: uv))
                    if row > 0 && column > 0 {
                        let i = UInt32(mesh.vertices.count - 1), previous = i - UInt32(side)
                        mesh.quad(previous - 1, previous, i, i - 1)
                    }
                }
            }
        }
        return mesh.build()
    }
}

struct MeshBuilder {
    var vertices: [Vertex] = []
    var indices: [UInt32] = []
    /// A byte a triangle: bit k is set where the side leaving corner k is the side of a polygon.
    private var sides: [UInt8] = []

    init(vertices: Int, triangles: Int) {
        self.vertices.reserveCapacity(vertices)
        indices.reserveCapacity(triangles * 3)
    }

    /// `sides` has bit k set where the side leaving corner k is the side of a polygon.
    mutating func triangle(_ a: UInt32, _ b: UInt32, _ c: UInt32, sides polygon: UInt8 = 7) {
        indices.append(a)
        indices.append(b)
        indices.append(c)
        sides.append(polygon)
    }

    mutating func quad(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) {
        // The diagonal from a to c is no side of the quad.
        triangle(a, b, c, sides: 3)
        triangle(a, c, d, sides: 6)
    }

    func build() -> Mesh {
        let known = sides.count * 3 == indices.count && sides.contains { $0 != 7 }
        return Mesh(vertices: vertices, indices: indices, strandColumns: 0, polygonEdges: known ? sides : nil)
    }
}
