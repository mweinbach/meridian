import Foundation

/// What a modeling view shows of a surface in place of its material.
public enum ModelingShading: String, Codable, Sendable, CaseIterable {
    /// The scene's own materials and light, as without a modeling view.
    case scene
    /// A neutral matte with a soft key, fill and rim that turn with the camera.
    case clay
    /// One of the built-in `Matcap` looks.
    case matcap
    /// The surface normal as a colour: x, y and z in red, green and blue.
    case normals
    /// A lettered and numbered checker in the surface's texture coordinates.
    case uvCheck
}

/// A look painted on a sphere and read by the direction a surface faces the
/// camera, so it needs no lights and shows form the same from every side.
/// All are made in code.
public enum Matcap: String, Codable, Sendable, CaseIterable {
    /// Warm matte clay with a faint sheen.
    case clay
    /// Translucent red wax with a tight highlight; shows fine detail.
    case redWax
    /// Pale and soft with a broad glow at the edges.
    case pearl
    /// Dark brushed metal; highlights slide along shallow bumps.
    case darkMetal
    /// A mirror in a studio of soft boxes over a horizon.
    case chrome
    /// Even black and white bands in the reflection. A band that kinks or
    /// changes width marks a bump or a break in curvature.
    case zebra
}

/// How a modeling view draws a surface. Data only: the Metal renderers and
/// the software renderer both draw from it and agree.
public struct ModelingView: Codable, Sendable, Equatable {
    public var shading: ModelingShading
    /// The look `shading: matcap` uses.
    public var matcap: Matcap
    /// How strongly creases darken and ridges lighten, 0...2. 0 is off.
    public var cavity: Float
    /// Polygon edges over the surface. Triangle diagonals are left out
    /// where the mesh knows the polygons it was cut from.
    public var wireframe: Bool
    /// Shade each triangle by its own plane instead of its smoothed normals.
    public var flat: Bool

    public static let cavityRange: ClosedRange<Float> = 0...2

    public init(shading: ModelingShading = .scene, matcap: Matcap = .clay, cavity: Float = 0,
                wireframe: Bool = false, flat: Bool = false) {
        self.shading = shading
        self.matcap = matcap
        self.cavity = cavity
        self.wireframe = wireframe
        self.flat = flat
    }

    /// Whether this draws a surface exactly as no modeling view does.
    public var isScene: Bool { shading == .scene && cavity == 0 && !wireframe && !flat }

    public func validate() throws {
        guard Self.cavityRange.contains(cavity) else {
            throw ModelingError("cavity must be 0...2, not \(cavity)")
        }
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case shading, matcap, cavity, wireframe, flat }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "modeling view")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(shading: try StrictKeys.optionalChoice(ModelingShading.self, in: c, forKey: .shading, as: "shading") ?? .scene,
                  matcap: try StrictKeys.optionalChoice(Matcap.self, in: c, forKey: .matcap, as: "matcap") ?? .clay,
                  cavity: try c.decodeIfPresent(Float.self, forKey: .cavity) ?? 0,
                  wireframe: try c.decodeIfPresent(Bool.self, forKey: .wireframe) ?? false,
                  flat: try c.decodeIfPresent(Bool.self, forKey: .flat) ?? false)
        try validate()
    }

    /// Writes only what differs from a plain scene view.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if shading != .scene { try c.encode(shading, forKey: .shading) }
        if matcap != .clay { try c.encode(matcap, forKey: .matcap) }
        if cavity != 0 { try c.encode(cavity, forKey: .cavity) }
        if wireframe { try c.encode(wireframe, forKey: .wireframe) }
        if flat { try c.encode(flat, forKey: .flat) }
    }
}

/// A brush outline lying on the surface: a ring of `radius` metres about
/// `point`, and a fainter one at `innerRadius` where the brush is at full
/// strength. `point` and `normal` are in the object's own space, before its
/// scale. When `objectSpace` is false (default), the radii are metres in the
/// world; when true, they are metres in the object's own space so the ring
/// matches a brush evaluated there even under non-uniform scale. `normal` is
/// the surface normal under the brush; a surface facing away from it, such as
/// the far wall of a thin part, is not marked.
public struct BrushRing: Sendable, Equatable {
    public var point, normal: V3
    public var radius, innerRadius: Float
    public var objectSpace: Bool

    public init(point: V3, normal: V3, radius: Float, innerRadius: Float = 0, objectSpace: Bool = false) {
        self.point = point
        self.normal = normal
        self.radius = radius
        self.innerRadius = innerRadius
        self.objectSpace = objectSpace
    }
}

/// A plane of symmetry, drawn as a thin line where it meets the surface.
/// With a `side` other than zero only the half of the plane on that side of
/// `point` is drawn, as the spokes of a radial symmetry need.
public struct SymmetryPlane: Sendable, Equatable {
    public var point, normal, side: V3

    public init(point: V3, normal: V3, side: V3 = .zero) {
        self.point = point
        self.normal = normal
        self.side = side
    }
}

/// Everything a modeling view adds to one draw: how its surface is shaded,
/// and the brush rings and symmetry planes lying on it. A tint laid over
/// the vertices of a live mesh shows wherever a draw has one of these.
public struct ModelingDisplay: Sendable, Equatable {
    public static let mostRings = 8
    public static let mostPlanes = 8

    public var view: ModelingView
    /// At most `mostRings` are drawn.
    public var rings: [BrushRing]
    /// At most `mostPlanes` are drawn.
    public var planes: [SymmetryPlane]
    /// Rows of the 3x3 matrix mapping a draw's baked-local delta back to the entity's
    /// unscaled object space when pitch, roll and scale are baked into the mesh vertices.
    var inverseBasis: (x: V3, y: V3, z: V3)?

    public init(_ view: ModelingView = ModelingView(), rings: [BrushRing] = [], planes: [SymmetryPlane] = []) {
        self.view = view
        self.rings = rings
        self.planes = planes
    }

    /// Adds a ring under the brush and one for each image the symmetry makes of it.
    public mutating func addRing(at point: V3, normal: V3, radius: Float, innerRadius: Float = 0,
                                 symmetry: BrushSymmetry = .none, objectSpace: Bool = false) {
        for copy in symmetry.copies where rings.count < Self.mostRings {
            rings.append(BrushRing(point: copy.point(point), normal: normalized(copy.direction(normal)),
                                   radius: radius, innerRadius: innerRadius, objectSpace: objectSpace))
        }
    }

    /// Adds the planes a symmetry mirrors across, then the spokes between
    /// its radial copies, as far as `mostPlanes` allows.
    public mutating func addPlanes(of symmetry: BrushSymmetry) {
        let axes = [V3(1, 0, 0), V3(0, 1, 0), V3(0, 0, 1)], names = ["x", "y", "z"]
        for (i, name) in names.enumerated() where symmetry.mirror.contains(name) && planes.count < Self.mostPlanes {
            planes.append(SymmetryPlane(point: symmetry.pivot, normal: axes[i]))
        }
        let count = symmetry.radial
        guard count > 1, let k = names.firstIndex(of: symmetry.axis) else { return }
        let a = axes[(k + 1) % 3], b = axes[(k + 2) % 3]
        // Opposite spokes of an even count lie in one plane.
        let whole = count.isMultiple(of: 2)
        for turn in 0..<(whole ? count / 2 : count) where planes.count < Self.mostPlanes {
            let angle = 2 * Float.pi * Float(turn) / Float(count)
            let along = a * cosf(angle) + b * sinf(angle), across = b * cosf(angle) - a * sinf(angle)
            planes.append(SymmetryPlane(point: symmetry.pivot, normal: across, side: whole ? .zero : along))
        }
    }

    /// The same display in another space: `point` maps a point of the
    /// object's space, `direction` a normal and `along` a direction lying
    /// in a surface.
    func mapped(point: (V3) -> V3, direction: (V3) -> V3, along: (V3) -> V3) -> ModelingDisplay {
        var result = self
        result.rings = rings.map {
            BrushRing(point: point($0.point), normal: $0.objectSpace ? normalized($0.normal) : normalized(direction($0.normal)),
                      radius: $0.radius, innerRadius: $0.innerRadius, objectSpace: $0.objectSpace)
        }
        result.planes = planes.map {
            SymmetryPlane(point: point($0.point), normal: normalized(direction($0.normal)),
                          side: $0.side == .zero ? .zero : normalized(along($0.side)))
        }
        return result
    }

    public static func == (a: ModelingDisplay, b: ModelingDisplay) -> Bool {
        a.view == b.view && a.rings == b.rings && a.planes == b.planes
    }
}

extension VertexTint {
    /// A mask: black over the surface, at most `depth` of the way, where `value` (0...1) is 1.
    public static func mask(_ value: Float, depth: Float = 0.6) -> VertexTint {
        VertexTint(color: .zero, strength: min(1, max(0, value)) * depth)
    }

    /// A weight from 0 (blue) through green and yellow to 1 (red).
    public static func weight(_ value: Float, strength: Float = 0.85) -> VertexTint {
        let t = min(1, max(0, value.isNaN ? 0 : value))
        let stops: [V3] = [V3(0.05, 0.10, 0.75), V3(0.0, 0.75, 0.85), V3(0.15, 0.80, 0.15), V3(0.95, 0.90, 0.10),
                           V3(0.90, 0.10, 0.05)]
        let x = t * Float(stops.count - 1), i = min(stops.count - 2, Int(x))
        return VertexTint(color: mix(stops[i], stops[i + 1], x - Float(i)), strength: strength)
    }

    /// The colour of face group `slot` of a palette of well separated hues.
    /// `FaceGroupColors` chooses slots so that groups that touch differ.
    public static func group(_ slot: Int, strength: Float = 0.7) -> VertexTint {
        // Golden-angle steps around the hue circle keep any run of slots apart.
        let hue = (Float(slot) * 0.618_034).truncatingRemainder(dividingBy: 1)
        let value: Float = slot / 8 % 2 == 0 ? 0.92 : 0.7
        let h = hue * 6, c = value * 0.62, x = c * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1))
        let rgb: V3 = switch Int(h) {
        case 0: V3(c, x, 0)
        case 1: V3(x, c, 0)
        case 2: V3(0, c, x)
        case 3: V3(0, x, c)
        case 4: V3(x, 0, c)
        default: V3(c, 0, x)
        }
        return VertexTint(color: rgb + V3(repeating: value - c), strength: strength)
    }
}

/// Chooses a colour for each face group so that groups sharing an edge or a
/// vertex get different ones.
public enum FaceGroupColors {
    /// `groups` names the group of each triangle and `indices` its three
    /// vertices. Returns a palette slot for each group number in
    /// `0...groups.max()`; pass it to `VertexTint.group`. Groups are
    /// coloured in order of their number, each taking the lowest slot no
    /// touching group has, so the same input gives the same colours.
    public static func slots(groups: [Int], indices: [UInt32], vertexCount: Int) throws -> [Int] {
        guard groups.count * 3 == indices.count else {
            throw ModelingError("face groups take one number a triangle: \(indices.count / 3), not \(groups.count)")
        }
        guard let most = groups.max() else { return [] }
        guard groups.allSatisfy({ $0 >= 0 }), most < 1 << 20 else {
            throw ModelingError("face group numbers must be 0...1048575")
        }
        if let bad = indices.first(where: { Int($0) >= vertexCount }) {
            throw ModelingError("a triangle names vertex \(bad) of \(vertexCount)")
        }
        // The groups meeting at each vertex, as a short sorted list.
        var meeting = [[Int32]](repeating: [], count: vertexCount)
        for (t, group) in groups.enumerated() {
            for k in 0..<3 {
                let v = Int(indices[t * 3 + k])
                if !meeting[v].contains(Int32(group)) { meeting[v].append(Int32(group)) }
            }
        }
        var touching = [Set<Int32>](repeating: [], count: most + 1)
        for list in meeting where list.count > 1 {
            for a in list { for b in list where a != b { touching[Int(a)].insert(b) } }
        }
        var slots = [Int](repeating: -1, count: most + 1)
        for group in 0...most {
            let taken = Set(touching[group].compactMap { slots[Int($0)] >= 0 ? slots[Int($0)] : nil })
            var slot = 0
            while taken.contains(slot) { slot += 1 }
            slots[group] = slot
        }
        return slots
    }
}
