import Foundation

/// One number or a short list of them, so a recipe may write `"scale": 2`
/// or `"scale": [1, 2, 1]`.
public struct FormValues: Codable, Sendable, Equatable {
    public var values: [Float]

    public init(_ values: [Float]) { self.values = values }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let one = try? c.decode(Float.self) { values = [one] } else { values = try c.decode([Float].self) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        if values.count == 1 { try c.encode(values[0]) } else { try c.encode(values) }
    }
}

/// One node of a form recipe: a solid, a combination of solids, or a
/// modifier applied to its children. A recipe is a tree of these, small
/// enough to write by hand, that `FormRecipe` turns into a dense mesh.
///
/// Lengths are metres and angles radians. Every solid is centred on its own
/// origin with Y up; `position`, `yaw`, `pitch`, `roll` and `scale` then place
/// the finished node in its parent. A modifier with several children works on
/// their union. `part` names the material slot for the node's surface, and
/// `color` gives that slot a base colour.
public struct FormNode: Codable, Sendable, Equatable {
    public static let solids = ["sphere", "ellipsoid", "box", "wedge", "capsule", "cylinder", "cone", "torus", "plane",
                                "prism", "tube", "revolve", "extrude"]
    public static let groups = ["union", "intersect", "subtract"]
    public static let modifiers = ["round", "shell", "elongate", "twist", "bend", "taper", "mirror", "repeat",
                                   "radial", "displace", "strata", "fracture"]
    public static let kinds = solids + groups + modifiers

    public static let maximumNodes = 4096
    public static let maximumDepth = 32
    public static let maximumPoints = 1024

    public var kind: String
    public var children: [FormNode]?
    /// Radius in metres over which combined or copied solids melt together.
    public var blend: Float?

    public var position: V3?
    public var yaw, pitch, roll: Float?
    public var scale: FormValues?
    public var part: String?
    public var color: V3?
    public var metallic, roughness: Float?

    public var radius, radius2, tubeRadius, height, round, thickness: Float?
    /// Ellipsoid: three radii. Tube: one radius per point.
    public var radii: [Float]?
    /// Box and wedge: full size. Elongate: length added along each axis. Map displacement: metres per repeat.
    public var size: FormValues?
    public var from, to: V3?
    public var normal: V3?
    public var offset: Float?
    public var sides: Int?
    public var points: [V3]?
    public var profile, outline: [V2]?

    public var angle, start, end: Float?
    public var axis, toward: String?
    public var count: FormValues?
    public var spacing: V3?
    public var centered: Bool?

    public var amplitude, frequency, lacunarity, gain, midpoint: Float?
    public var seed: UInt32?
    public var octaves: Int?
    public var noise, map, channel, projection: String?

    public init(kind: String) { self.kind = kind }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case kind, children, blend, position, yaw, pitch, roll, scale, part, color, metallic, roughness
        case radius, radius2, tubeRadius, height, round, thickness, radii, size, from, to, normal, offset, sides
        case points, profile, outline, angle, start, end, axis, toward, count, spacing, centered
        case amplitude, frequency, lacunarity, gain, midpoint, seed, octaves, noise, map, channel, projection
    }

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    /// Fields every node takes, whatever its kind.
    static let common: Set<String> = ["kind", "position", "yaw", "pitch", "roll", "scale", "part", "color",
                                      "metallic", "roughness"]

    /// The fields each kind reads beyond the common ones. Any other is
    /// refused, so a misspelt or misplaced field cannot pass silently.
    static let accepted: [String: Set<String>] = [
        "sphere": ["radius"], "ellipsoid": ["radii"], "box": ["size", "round"],
        "capsule": ["from", "to", "radius", "radius2"],
        "cylinder": ["radius", "height", "round", "from", "to"],
        "cone": ["radius", "radius2", "height", "round", "from", "to"],
        "torus": ["radius", "tubeRadius"], "plane": ["normal", "offset"], "wedge": ["size"],
        "prism": ["sides", "radius", "height", "round"], "tube": ["points", "radius", "radii", "blend"],
        "revolve": ["profile"], "extrude": ["outline", "height"],
        "union": ["children", "blend"], "intersect": ["children", "blend"], "subtract": ["children", "blend"],
        "round": ["children", "radius"], "shell": ["children", "thickness"], "elongate": ["children", "size"],
        "twist": ["children", "angle", "axis"], "bend": ["children", "angle", "axis", "toward"],
        "taper": ["children", "start", "end", "axis"], "mirror": ["children", "axis", "blend"],
        "repeat": ["children", "count", "spacing", "centered", "blend"],
        "radial": ["children", "count", "axis", "angle", "blend"],
        "displace": ["children", "amplitude", "noise", "frequency", "seed", "octaves", "lacunarity", "gain",
                     "map", "channel", "projection", "axis", "size", "midpoint"],
        "strata": ["children", "thickness", "amplitude", "angle", "axis", "seed", "blend"],
        "fracture": ["children", "count", "amplitude", "seed", "blend"],
    ]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(String.self, forKey: .kind)
        guard let fields = FormNode.accepted[kind] else {
            throw ModelingError("Unknown form kind \"\(kind)\". Use one of: \(FormNode.kinds.joined(separator: ", "))")
        }
        for key in try decoder.container(keyedBy: AnyKey.self).allKeys.map(\.stringValue).sorted()
        where !fields.contains(key) && !FormNode.common.contains(key) {
            let known = CodingKeys(rawValue: key) != nil
            throw ModelingError(known ? "\(key) does not apply to a \(kind). It takes: \(fields.sorted().joined(separator: ", "))"
                                : "Unknown field \"\(key)\" on a \(kind). It takes: \(fields.sorted().joined(separator: ", "))")
        }
        func read<T: Decodable>(_ key: CodingKeys) throws -> T? {
            do { return try c.decodeIfPresent(T.self, forKey: key) } catch {
                throw ModelingError("\(key.rawValue) on a \(kind) has the wrong type")
            }
        }
        children = try c.decodeIfPresent([FormNode].self, forKey: .children)
        blend = try read(.blend); position = try read(.position)
        yaw = try read(.yaw); pitch = try read(.pitch); roll = try read(.roll); scale = try read(.scale)
        part = try read(.part); color = try read(.color); metallic = try read(.metallic); roughness = try read(.roughness)
        radius = try read(.radius); radius2 = try read(.radius2); tubeRadius = try read(.tubeRadius)
        height = try read(.height); round = try read(.round); thickness = try read(.thickness)
        radii = try read(.radii); size = try read(.size); from = try read(.from); to = try read(.to)
        normal = try read(.normal); offset = try read(.offset); sides = try read(.sides)
        points = try read(.points); profile = try read(.profile); outline = try read(.outline)
        angle = try read(.angle); start = try read(.start); end = try read(.end)
        axis = try read(.axis); toward = try read(.toward); count = try read(.count)
        spacing = try read(.spacing); centered = try read(.centered)
        amplitude = try read(.amplitude); frequency = try read(.frequency); lacunarity = try read(.lacunarity)
        gain = try read(.gain); midpoint = try read(.midpoint); seed = try read(.seed); octaves = try read(.octaves)
        noise = try read(.noise); map = try read(.map); channel = try read(.channel); projection = try read(.projection)
    }

    /// Nodes in this subtree, and how deep it goes.
    var extent: (nodes: Int, depth: Int) {
        (children ?? []).reduce((1, 1)) { total, child in
            let e = child.extent
            return (total.0 + e.nodes, max(total.1, e.depth + 1))
        }
    }

    /// Every texture key the subtree displaces from.
    public var maps: [String] {
        (map.map { [$0] } ?? []) + (children ?? []).flatMap(\.maps)
    }
}
