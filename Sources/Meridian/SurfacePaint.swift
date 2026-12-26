import Foundation

/// A material channel a paint layer can write.
public enum PaintChannel: String, Codable, CaseIterable, Sendable, Comparable {
    case color, roughness, metallic, height, emission, occlusion

    /// Colour channels hold three values; the rest hold one.
    public var width: Int { self == .color || self == .emission ? 3 : 1 }

    public static func < (a: PaintChannel, b: PaintChannel) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }
}

/// How a layer combines with what lies under it, per channel.
public enum PaintBlend: String, Codable, CaseIterable, Sendable {
    case normal, multiply, add, subtract, screen, overlay, max, min
}

/// Values for some channels, in linear units. Colour reads as an sRGB
/// "#rrggbb" string or a linear [r, g, b] array and is kept linear.
public struct PaintValues: Codable, Sendable, Equatable {
    public var color, emission: V3?
    public var roughness, metallic, occlusion: Float?
    /// -1...1 around a neutral 0. The document's `heightScale` says how many metres 1 is.
    public var height: Float?

    public init(color: V3? = nil, roughness: Float? = nil, metallic: Float? = nil, height: Float? = nil,
                emission: V3? = nil, occlusion: Float? = nil) {
        self.color = color
        self.roughness = roughness
        self.metallic = metallic
        self.height = height
        self.emission = emission
        self.occlusion = occlusion
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case color, roughness, metallic, height, emission, occlusion }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "paint values")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func colour(_ key: CodingKeys) throws -> V3? {
            guard c.contains(key) else { return nil }
            if let text = try? c.decode(String.self, forKey: key) {
                guard let value = Self.hex(text) else {
                    throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "Use \"#rrggbb\" or [r, g, b]")
                }
                return value
            }
            return try c.decode(V3.self, forKey: key)
        }
        self.init(color: try colour(.color), roughness: try c.decodeIfPresent(Float.self, forKey: .roughness),
                  metallic: try c.decodeIfPresent(Float.self, forKey: .metallic), height: try c.decodeIfPresent(Float.self, forKey: .height),
                  emission: try colour(.emission), occlusion: try c.decodeIfPresent(Float.self, forKey: .occlusion))
    }

    /// A linear colour from an sRGB "#rrggbb" string.
    public static func hex(_ text: String) -> V3? {
        guard text.hasPrefix("#"), text.count == 7, let bits = UInt32(text.dropFirst(), radix: 16) else { return nil }
        let table = TextureTransfer.byte
        return V3(table[Int(bits >> 16 & 255)], table[Int(bits >> 8 & 255)], table[Int(bits & 255)])
    }

    /// The channels these values set, in channel order.
    public var channels: [PaintChannel] {
        PaintChannel.allCases.filter { self[$0] != nil }
    }

    public subscript(channel: PaintChannel) -> V3? {
        switch channel {
        case .color: return color
        case .emission: return emission
        case .roughness: return roughness.map { V3(repeating: $0) }
        case .metallic: return metallic.map { V3(repeating: $0) }
        case .height: return height.map { V3(repeating: $0) }
        case .occlusion: return occlusion.map { V3(repeating: $0) }
        }
    }

    func validate(_ place: String) throws {
        for (name, value) in [("color", color), ("emission", emission)] {
            guard let value else { continue }
            let limit: Float = name == "color" ? 1 : 64
            guard value.x.isFinite, value.y.isFinite, value.z.isFinite, value.min() >= 0, value.max() <= limit else {
                throw ModelingError("\(place): \(name) must be linear RGB in 0...\(Int(limit)), or \"#rrggbb\"")
            }
        }
        for (name, value) in [("roughness", roughness), ("metallic", metallic), ("occlusion", occlusion)] {
            guard value.map({ (0...1).contains($0) }) != false else { throw ModelingError("\(place): \(name) must be 0...1") }
        }
        guard height.map({ (-1...1).contains($0) }) != false else { throw ModelingError("\(place): height must be -1...1") }
    }
}

/// What a fill layer lays over the whole surface: constant values, a
/// registered material set, or a texture graph, placed by the UVs, by box
/// projection from three sides, or flat along one direction.
public struct PaintFill: Codable, Sendable, Equatable {
    public enum Projection: String, Codable, CaseIterable, Sendable { case uv, box, plane }

    /// A texture graph made for this fill: nodes and outputs as `generateTexture` takes them.
    public struct Graph: Codable, Sendable, Equatable {
        public var nodes: [String: TextureNode]
        public var outputs: [String: TextureValue]
        /// Pixels per side, 64...4096, default 512.
        public var size: Int?
        public var seed: UInt32?

        public init(nodes: [String: TextureNode], outputs: [String: TextureValue], size: Int? = nil, seed: UInt32? = nil) {
            self.nodes = nodes
            self.outputs = outputs
            self.size = size
            self.seed = seed
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case nodes, outputs, size, seed }

        public init(from decoder: Decoder) throws {
            try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "fill graph")
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(nodes: try c.decode([String: TextureNode].self, forKey: .nodes),
                      outputs: try c.decode([String: TextureValue].self, forKey: .outputs),
                      size: try c.decodeIfPresent(Int.self, forKey: .size), seed: try c.decodeIfPresent(UInt32.self, forKey: .seed))
        }

        package var textureGraph: TextureGraph {
            let side = size ?? 512
            return TextureGraph(nodes: nodes, outputs: outputs, width: side, height: side, seed: seed ?? 1)
        }
    }

    /// Constant values. With a material or graph they replace the channels they name.
    public var values: PaintValues?
    /// A registered texture set: <material>/color, /orm, /height and /emission.
    public var material: String?
    public var graph: Graph?
    public var projection: Projection?
    /// Repeats per UV unit for uv; repeats per metre for box and plane. 1e-4...1e4.
    public var scale: Float?
    /// Radians, about the projection's own axis.
    public var rotation: Float?
    public var offset: V2?
    /// Direction a plane projection looks along, default [0, 0, 1].
    public var axis: V3?
    /// How sharply box projection turns from one side to the next, 1...64, default 8.
    public var sharpness: Float?
    /// Box only. Width over which adjacent box projections fade into one another,
    /// 0...0.5, matching `UVMapping.blend`. When set, replaces `sharpness`.
    public var blend: Float?

    public init(values: PaintValues? = nil, material: String? = nil, graph: Graph? = nil, projection: Projection? = nil,
                scale: Float? = nil, rotation: Float? = nil, offset: V2? = nil, axis: V3? = nil, sharpness: Float? = nil,
                blend: Float? = nil) {
        self.values = values
        self.material = material
        self.graph = graph
        self.projection = projection
        self.scale = scale
        self.rotation = rotation
        self.offset = offset
        self.axis = axis
        self.sharpness = sharpness
        self.blend = blend
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case values, material, graph, projection, scale, rotation, offset, axis, sharpness, blend }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "fill")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(values: try c.decodeIfPresent(PaintValues.self, forKey: .values), material: try c.decodeIfPresent(String.self, forKey: .material),
                  graph: try c.decodeIfPresent(Graph.self, forKey: .graph), projection: try c.decodeIfPresent(Projection.self, forKey: .projection),
                  scale: try c.decodeIfPresent(Float.self, forKey: .scale), rotation: try c.decodeIfPresent(Float.self, forKey: .rotation),
                  offset: try c.decodeIfPresent(V2.self, forKey: .offset), axis: try c.decodeIfPresent(V3.self, forKey: .axis),
                  sharpness: try c.decodeIfPresent(Float.self, forKey: .sharpness),
                  blend: try c.decodeIfPresent(Float.self, forKey: .blend))
    }

    func validate(_ place: String) throws {
        guard values != nil || material != nil || graph != nil else {
            throw ModelingError("\(place): a fill needs values, a material or a graph")
        }
        guard material == nil || graph == nil else { throw ModelingError("\(place): give a fill a material or a graph, not both") }
        try values?.validate(place)
        if let material { guard !material.isEmpty else { throw ModelingError("\(place): material must name a texture set") } }
        if let graph {
            guard (64...4096).contains(graph.size ?? 512) else { throw ModelingError("\(place): graph size must be 64...4096") }
            guard !graph.outputs.isEmpty else { throw ModelingError("\(place): the graph needs outputs") }
        }
        guard (1e-4...1e4).contains(scale ?? 1) else { throw ModelingError("\(place): scale must be 0.0001...10000") }
        guard (rotation ?? 0).isFinite, abs(rotation ?? 0) <= 1e3 else { throw ModelingError("\(place): rotation must be finite radians") }
        guard offset.map({ $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 1e6 && abs($0.y) <= 1e6 }) != false else {
            throw ModelingError("\(place): offset must be finite")
        }
        if let axis { guard PolyBuilder.valid(axis), length(axis) > 1e-6 else { throw ModelingError("\(place): axis must be a nonzero direction") } }
        guard (1...64).contains(sharpness ?? 8) else { throw ModelingError("\(place): sharpness must be 1...64") }
        if let blend {
            guard projection == .box else { throw ModelingError("\(place): blend needs the box projection") }
            guard UVMapping.blendRange.contains(blend) else { throw ModelingError("\(place): blend must be 0...0.5") }
        }
    }
}

/// One source of a generated mask. Each is read from the surface itself,
/// then shaped by levels, gamma, blur and invert in that order, and folded
/// into the mask.
public struct PaintMaskGenerator: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// Convex edges and ridges: 0 on flat or hollow surface, toward 1 on sharp outer edges.
        case curvature
        /// Hollows and inner corners, the opposite of curvature.
        case cavity
        /// How much of the sky a point cannot see within `radius`: 1 is fully hidden.
        case occlusion
        /// How much the surface faces `direction`: 1 facing it, 0 side on or away.
        case facing
        /// Place along `direction` through the surface's bounds, 0 at the low end and 1 at the high end.
        case height
        /// Seeded 3D noise in 0...1 at `scale` features per metre.
        case noise
        /// 1 on the listed model part, 0 elsewhere.
        case part
        /// A channel of a registered texture, read by the UVs.
        case map
    }
    public enum Combine: String, Codable, CaseIterable, Sendable { case multiply, add, subtract }

    public var kind: Kind
    /// Metres. Curvature and cavity: how wide an edge reads, default 1% of the surface size. Occlusion: how far rays look, default 10%.
    public var radius: Float?
    /// Facing and height: default [0, 1, 0].
    public var direction: V3?
    /// Noise features per metre, 1e-3...1e5, default 10.
    public var scale: Float?
    public var octaves: Int?
    public var seed: UInt32?
    public var part: Int?
    public var map: String?
    /// r, g, b or a, default r.
    public var channel: String?
    /// Occlusion rays per sample, 4...256, default 32.
    public var rays: Int?
    /// Input range [low, high] stretched to 0...1, default [0, 1]. low above high reverses it.
    public var levels: V2?
    /// Power after levels, 0.05...20, default 1.
    public var gamma: Float?
    /// Softening radius in metres, default 0.
    public var blur: Float?
    public var invert: Bool?
    /// How this generator folds into the mask so far, default multiply.
    public var combine: Combine?

    public init(kind: Kind, radius: Float? = nil, direction: V3? = nil, scale: Float? = nil, octaves: Int? = nil, seed: UInt32? = nil,
                part: Int? = nil, map: String? = nil, channel: String? = nil, rays: Int? = nil, levels: V2? = nil, gamma: Float? = nil,
                blur: Float? = nil, invert: Bool? = nil, combine: Combine? = nil) {
        self.kind = kind
        self.radius = radius
        self.direction = direction
        self.scale = scale
        self.octaves = octaves
        self.seed = seed
        self.part = part
        self.map = map
        self.channel = channel
        self.rays = rays
        self.levels = levels
        self.gamma = gamma
        self.blur = blur
        self.invert = invert
        self.combine = combine
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case kind, radius, direction, scale, octaves, seed, part, map, channel, rays, levels, gamma, blur, invert, combine
    }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "mask generator")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(kind: try c.decode(Kind.self, forKey: .kind), radius: try c.decodeIfPresent(Float.self, forKey: .radius),
                  direction: try c.decodeIfPresent(V3.self, forKey: .direction), scale: try c.decodeIfPresent(Float.self, forKey: .scale),
                  octaves: try c.decodeIfPresent(Int.self, forKey: .octaves), seed: try c.decodeIfPresent(UInt32.self, forKey: .seed),
                  part: try c.decodeIfPresent(Int.self, forKey: .part), map: try c.decodeIfPresent(String.self, forKey: .map),
                  channel: try c.decodeIfPresent(String.self, forKey: .channel), rays: try c.decodeIfPresent(Int.self, forKey: .rays),
                  levels: try c.decodeIfPresent(V2.self, forKey: .levels), gamma: try c.decodeIfPresent(Float.self, forKey: .gamma),
                  blur: try c.decodeIfPresent(Float.self, forKey: .blur), invert: try c.decodeIfPresent(Bool.self, forKey: .invert),
                  combine: try c.decodeIfPresent(Combine.self, forKey: .combine))
    }

    func validate(_ place: String) throws {
        let fields: [Kind: Set<String>] = [
            .curvature: ["radius"], .cavity: ["radius"], .occlusion: ["radius", "rays"], .facing: ["direction"],
            .height: ["direction"], .noise: ["scale", "octaves", "seed"], .part: ["part"], .map: ["map", "channel"]
        ]
        let given: [(String, Bool)] = [("radius", radius != nil), ("direction", direction != nil), ("scale", scale != nil),
                                       ("octaves", octaves != nil), ("seed", seed != nil), ("part", part != nil), ("map", map != nil),
                                       ("channel", channel != nil), ("rays", rays != nil)]
        for (name, present) in given where present && !fields[kind]!.contains(name) {
            throw ModelingError("\(place): a \(kind.rawValue) generator takes no \(name)")
        }
        guard (1e-6...1e6).contains(radius ?? 1) else { throw ModelingError("\(place): radius must be 0.000001...1000000 m") }
        if let direction { guard PolyBuilder.valid(direction), length(direction) > 1e-6 else { throw ModelingError("\(place): direction must be nonzero") } }
        guard (1e-3...1e5).contains(scale ?? 10) else { throw ModelingError("\(place): noise scale must be 0.001...100000 per metre") }
        guard (1...8).contains(octaves ?? 4) else { throw ModelingError("\(place): octaves must be 1...8") }
        guard (4...256).contains(rays ?? 32) else { throw ModelingError("\(place): rays must be 4...256") }
        if kind == .part { guard let part, (0...4095).contains(part) else { throw ModelingError("\(place): a part generator needs part 0...4095") } }
        if kind == .map { guard let map, !map.isEmpty else { throw ModelingError("\(place): a map generator needs a texture key in map") } }
        guard ["r", "g", "b", "a"].contains(channel ?? "r") else { throw ModelingError("\(place): channel must be r, g, b or a") }
        guard levels.map({ $0.x.isFinite && $0.y.isFinite && $0.x != $0.y && abs($0.x) <= 16 && abs($0.y) <= 16 }) != false else {
            throw ModelingError("\(place): levels must be two different numbers in -16...16")
        }
        guard (0.05...20).contains(gamma ?? 1) else { throw ModelingError("\(place): gamma must be 0.05...20") }
        guard (0...1e6).contains(blur ?? 0) else { throw ModelingError("\(place): blur must be 0...1000000 m") }
    }
}

/// Where a layer shows. Generated sources fold together from `base`, then
/// painted strokes lay values on top; erasing a painted stroke shows the
/// generated value again.
public struct PaintMask: Codable, Sendable, Equatable {
    /// Starting value before the generators, 0...1, default 1.
    public var base: Float?
    public var generators: [PaintMaskGenerator]?
    public var strokes: [PaintStroke]?
    /// Flattened painted mask, a file beside the document.
    public var pixels: String?

    public init(base: Float? = nil, generators: [PaintMaskGenerator]? = nil, strokes: [PaintStroke]? = nil, pixels: String? = nil) {
        self.base = base
        self.generators = generators
        self.strokes = strokes
        self.pixels = pixels
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case base, generators, strokes, pixels }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "mask")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(base: try c.decodeIfPresent(Float.self, forKey: .base),
                  generators: try c.decodeIfPresent([PaintMaskGenerator].self, forKey: .generators),
                  strokes: try c.decodeIfPresent([PaintStroke].self, forKey: .strokes), pixels: try c.decodeIfPresent(String.self, forKey: .pixels))
    }

    var painted: Bool { !(strokes ?? []).isEmpty || pixels != nil }
}

/// What a stroke does to the layer or mask it is laid on.
public enum PaintTool: String, Codable, CaseIterable, Sendable {
    /// Lay the stroke's values down.
    case paint
    /// Take coverage away.
    case erase
    /// Soften what is already there.
    case blur
    /// Drag what is there along the stroke's travel.
    case smudge
    /// Copy what the surface shows at `clone` metres away.
    case clone
}

/// A greyscale picture that shapes each dab.
public struct PaintStamp: Codable, Sendable, Equatable {
    public enum Rotation: String, Codable, CaseIterable, Sendable {
        /// Turn with the direction the stroke travels.
        case follow
        /// Hold `angle`.
        case fixed
        /// A different angle for every dab, from `seed`.
        case seeded
    }
    /// A registered texture key.
    public var texture: String
    public var channel: String?
    public var rotation: Rotation?
    /// Radians, added to the rotation.
    public var angle: Float?
    public var seed: UInt32?

    public init(texture: String, channel: String? = nil, rotation: Rotation? = nil, angle: Float? = nil, seed: UInt32? = nil) {
        self.texture = texture
        self.channel = channel
        self.rotation = rotation
        self.angle = angle
        self.seed = seed
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case texture, channel, rotation, angle, seed }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "stamp")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(texture: try c.decode(String.self, forKey: .texture), channel: try c.decodeIfPresent(String.self, forKey: .channel),
                  rotation: try c.decodeIfPresent(Rotation.self, forKey: .rotation), angle: try c.decodeIfPresent(Float.self, forKey: .angle),
                  seed: try c.decodeIfPresent(UInt32.self, forKey: .seed))
    }
}

/// One saved stroke of a paint layer or of a mask. The brush's strength
/// is the flow: how much each dab lays down. `opacity` caps what the whole
/// stroke can reach, however often it passes over a spot.
public struct PaintStroke: Codable, Sendable, Equatable {
    public var brush: BrushStroke
    public var tool: PaintTool?
    /// Paint: the channel values to lay down. Channels it leaves out are not touched.
    public var values: PaintValues?
    /// Painting a mask: the value to lay down, 0...1, default 1.
    public var mask: Float?
    public var opacity: Float?
    public var stamp: PaintStamp?
    /// Clone: object-space offset from each point to where it copies from.
    public var clone: V3?
    /// Paint the connected front patch and the first opposing exit face behind the dab within `depth` (default twice the radius), stopping before surfaces further behind.
    public var paintThrough: Bool?
    /// Maximum distance in metres behind the dab that `paintThrough` reaches (0.000001...1000000).
    /// Nil uses twice the dab's radius. Requires `paintThrough == true`.
    public var depth: Float?
    /// Lay one separate dab at each sample with no interpolation between samples.
    public var dots: Bool?

    public init(brush: BrushStroke, tool: PaintTool? = nil, values: PaintValues? = nil, mask: Float? = nil, opacity: Float? = nil,
                stamp: PaintStamp? = nil, clone: V3? = nil, paintThrough: Bool? = nil, depth: Float? = nil, dots: Bool? = nil) {
        self.brush = brush
        self.tool = tool
        self.values = values
        self.mask = mask
        self.opacity = opacity
        self.stamp = stamp
        self.clone = clone
        self.paintThrough = paintThrough
        self.depth = depth
        self.dots = dots
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case brush, tool, values, mask, opacity, stamp, clone, paintThrough, depth, dots }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "paint stroke")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(brush: try c.decode(BrushStroke.self, forKey: .brush), tool: try c.decodeIfPresent(PaintTool.self, forKey: .tool),
                  values: try c.decodeIfPresent(PaintValues.self, forKey: .values), mask: try c.decodeIfPresent(Float.self, forKey: .mask),
                  opacity: try c.decodeIfPresent(Float.self, forKey: .opacity), stamp: try c.decodeIfPresent(PaintStamp.self, forKey: .stamp),
                  clone: try c.decodeIfPresent(V3.self, forKey: .clone),
                  paintThrough: try c.decodeIfPresent(Bool.self, forKey: .paintThrough),
                  depth: try c.decodeIfPresent(Float.self, forKey: .depth),
                  dots: try c.decodeIfPresent(Bool.self, forKey: .dots))
    }

    var flow: Float { brush.strength }

    func validate(_ place: String, onMask: Bool) throws {
        do { try brush.validate() } catch let error as ModelingError { throw ModelingError("\(place): \(error.description)") }
        guard !brush.samples.isEmpty else { throw ModelingError("\(place): a stroke needs at least one sample") }
        let tool = self.tool ?? .paint
        try values?.validate(place)
        if onMask {
            guard values == nil else { throw ModelingError("\(place): a mask stroke takes mask, not values") }
            guard (0...1).contains(mask ?? 1) else { throw ModelingError("\(place): mask must be 0...1") }
        } else {
            guard mask == nil else { throw ModelingError("\(place): mask is only for strokes on a mask") }
            if tool == .paint { guard values.map({ !$0.channels.isEmpty }) == true else { throw ModelingError("\(place): a paint stroke needs values") } }
        }
        guard tool == .paint || values == nil || onMask else { throw ModelingError("\(place): only the paint tool takes values") }
        guard (0...1).contains(opacity ?? 1) else { throw ModelingError("\(place): opacity must be 0...1") }
        if let depth {
            guard paintThrough == true else { throw ModelingError("\(place): depth requires paintThrough: true") }
            guard depth.isFinite, (1e-6...1e6).contains(depth) else { throw ModelingError("\(place): depth must be 0.000001...1000000 m") }
        }
        if tool == .clone {
            guard let clone, PolyBuilder.valid(clone), length(clone) > 0 else { throw ModelingError("\(place): clone needs a nonzero offset") }
        } else if clone != nil { throw ModelingError("\(place): clone is only for the clone tool") }
        if let stamp {
            guard !stamp.texture.isEmpty, ["r", "g", "b", "a"].contains(stamp.channel ?? "r") else {
                throw ModelingError("\(place): a stamp needs a texture key and a channel of r, g, b or a")
            }
            guard (stamp.angle ?? 0).isFinite, abs(stamp.angle ?? 0) <= 1e3 else { throw ModelingError("\(place): stamp angle must be finite radians") }
        }
    }
}

/// One entry of a document's layer stack.
public struct PaintLayer: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case paint, fill, group }

    /// Unique in the document, 1...64 characters.
    public var name: String
    public var kind: Kind
    /// Channels this layer writes. Default: a paint layer every channel its strokes name,
    /// a fill every channel its source gives, a group every channel.
    public var channels: [PaintChannel]?
    /// 0...1, default 1.
    public var opacity: Float?
    /// Blend mode for every channel, default normal.
    public var blend: PaintBlend?
    /// Blend modes for single channels, over `blend`.
    public var channelBlend: [String: PaintBlend]?
    public var visible: Bool?
    public var mask: PaintMask?
    public var strokes: [PaintStroke]?
    /// Flattened strokes, a file beside the document. Strokes after it are laid on top.
    public var pixels: String?
    public var fill: PaintFill?
    /// A group's own layers, bottom first.
    public var layers: [PaintLayer]?

    public init(name: String, kind: Kind, channels: [PaintChannel]? = nil, opacity: Float? = nil, blend: PaintBlend? = nil,
                channelBlend: [String: PaintBlend]? = nil, visible: Bool? = nil, mask: PaintMask? = nil, strokes: [PaintStroke]? = nil,
                pixels: String? = nil, fill: PaintFill? = nil, layers: [PaintLayer]? = nil) {
        self.name = name
        self.kind = kind
        self.channels = channels
        self.opacity = opacity
        self.blend = blend
        self.channelBlend = channelBlend
        self.visible = visible
        self.mask = mask
        self.strokes = strokes
        self.pixels = pixels
        self.fill = fill
        self.layers = layers
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case name, kind, channels, opacity, blend, channelBlend, visible, mask, strokes, pixels, fill, layers
    }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "layer")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(name: try c.decode(String.self, forKey: .name), kind: try c.decode(Kind.self, forKey: .kind),
                  channels: try c.decodeIfPresent([PaintChannel].self, forKey: .channels), opacity: try c.decodeIfPresent(Float.self, forKey: .opacity),
                  blend: try c.decodeIfPresent(PaintBlend.self, forKey: .blend),
                  channelBlend: try c.decodeIfPresent([String: PaintBlend].self, forKey: .channelBlend),
                  visible: try c.decodeIfPresent(Bool.self, forKey: .visible), mask: try c.decodeIfPresent(PaintMask.self, forKey: .mask),
                  strokes: try c.decodeIfPresent([PaintStroke].self, forKey: .strokes), pixels: try c.decodeIfPresent(String.self, forKey: .pixels),
                  fill: try c.decodeIfPresent(PaintFill.self, forKey: .fill), layers: try c.decodeIfPresent([PaintLayer].self, forKey: .layers))
    }

    /// The channels the layer writes once defaults are filled in. `available`
    /// gives a fill's channels from its source.
    func written(_ available: (PaintFill) -> [PaintChannel]) -> [PaintChannel] {
        if let channels { return channels.sorted() }
        switch kind {
        case .group: return PaintChannel.allCases
        case .fill: return fill.map(available) ?? []
        case .paint:
            var set = Set<PaintChannel>()
            for stroke in strokes ?? [] { set.formUnion(stroke.values?.channels ?? []) }
            return set.isEmpty ? [.color] : set.sorted()
        }
    }

    /// Blend mode of one channel.
    public func blend(for channel: PaintChannel) -> PaintBlend { channelBlend?[channel.rawValue] ?? blend ?? .normal }

    var editable: Bool { kind == .paint }
}

/// A named painting of a model's surface: an ordered stack of layers over
/// one part of a mesh or model, or over all parts that share a UV layout,
/// at a fixed texture size. It produces a colour, normal and
/// occlusion-roughness-metal set, with height and emission maps when used.
/// Strokes are stored in object space, so a changed mesh replays them.
public struct SurfacePaint: Codable, Sendable, Equatable {
    public static let maximumLayers = 64
    public static let maximumStrokes = 100_000
    public static let maximumGenerators = 16
    public static let maximumDepth = 8

    public var name: String
    /// A shape, mesh or model asset, read at rest.
    public var source: String
    /// One model part, or nil for every part. All parts must share one UV layout.
    public var part: Int?
    /// 256...8192 pixels each.
    public var width, height: Int
    /// Metres of relief that a height of 1 stands for, 1e-6...10, default 0.01.
    public var heightScale: Float?
    /// The mesh's own tangent-space normal map, a registered texture key. Height detail is laid over it.
    public var normalMap: String?
    /// Values under every layer. Default grey 0.5, roughness 0.5, no metal, height 0, no emission, occlusion 1.
    public var base: PaintValues?
    /// Bottom first.
    public var layers: [PaintLayer]

    public init(name: String, source: String, part: Int? = nil, width: Int, height: Int, heightScale: Float? = nil,
                normalMap: String? = nil, base: PaintValues? = nil, layers: [PaintLayer] = []) {
        self.name = name
        self.source = source
        self.part = part
        self.width = width
        self.height = height
        self.heightScale = heightScale
        self.normalMap = normalMap
        self.base = base
        self.layers = layers
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case name, source, part, width, height, heightScale, normalMap, base, layers }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "paint document")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(name: try c.decode(String.self, forKey: .name), source: try c.decode(String.self, forKey: .source),
                  part: try c.decodeIfPresent(Int.self, forKey: .part), width: try c.decode(Int.self, forKey: .width),
                  height: try c.decode(Int.self, forKey: .height), heightScale: try c.decodeIfPresent(Float.self, forKey: .heightScale),
                  normalMap: try c.decodeIfPresent(String.self, forKey: .normalMap), base: try c.decodeIfPresent(PaintValues.self, forKey: .base),
                  layers: try c.decodeIfPresent([PaintLayer].self, forKey: .layers) ?? [])
    }

    /// The document as saved: keys sorted, so the same document gives the same bytes.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> SurfacePaint {
        do { return try JSONDecoder().decode(SurfacePaint.self, from: data) } catch let error as DecodingError {
            throw ModelingError("The paint document does not read: \(Self.explain(error))")
        }
    }

    /// Read one part of a document, such as a layer or a stroke, from JSON.
    /// Errors name `place` and the field that does not read.
    public static func read<T: Decodable>(_ type: T.Type, from data: Data, at place: String) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: data) } catch let error as DecodingError {
            throw ModelingError("\(place): \(Self.explain(error))")
        }
    }

    static func explain(_ error: DecodingError) -> String {
        func place(_ context: DecodingError.Context) -> String {
            let path = context.codingPath.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".")
            return path.isEmpty ? context.debugDescription : "\(path): \(context.debugDescription)"
        }
        switch error {
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context): return place(context)
        case .keyNotFound(let key, let context): return "\(place(context)) (missing \(key.stringValue))"
        @unknown default: return "\(error)"
        }
    }

    public var resolvedHeightScale: Float { heightScale ?? 0.01 }

    /// Every layer, depth first, groups before their children.
    public var allLayers: [PaintLayer] {
        func walk(_ layers: [PaintLayer]) -> [PaintLayer] { layers.flatMap { [$0] + walk($0.layers ?? []) } }
        return walk(layers)
    }

    /// The path of indices to a named layer, or nil.
    public func path(of name: String) -> [Int]? {
        func find(_ layers: [PaintLayer], _ prefix: [Int]) -> [Int]? {
            for (i, layer) in layers.enumerated() {
                if layer.name == name { return prefix + [i] }
                if let found = find(layer.layers ?? [], prefix + [i]) { return found }
            }
            return nil
        }
        return find(layers, [])
    }

    public func layer(_ name: String) -> PaintLayer? { allLayers.first { $0.name == name } }

    /// Change one named layer in place, wherever it sits in the stack.
    public mutating func update(_ name: String, _ change: (inout PaintLayer) throws -> Void) throws {
        guard let path = path(of: name) else { throw ModelingError("No layer named \(name)") }
        func apply(_ layers: inout [PaintLayer], _ rest: ArraySlice<Int>) throws {
            let i = rest.first!
            if rest.count == 1 { try change(&layers[i]) } else {
                var children = layers[i].layers ?? []
                try apply(&children, rest.dropFirst())
                layers[i].layers = children
            }
        }
        try apply(&layers, path[...])
    }

    /// Check every value and name. Errors name the layer they are about.
    public func validate() throws {
        guard !name.isEmpty, name.utf8.count <= 128 else { throw ModelingError("A paint document needs a name of 1...128 bytes") }
        guard !source.isEmpty else { throw ModelingError("A paint document needs a source mesh, model or shape") }
        guard (256...8192).contains(width), (256...8192).contains(height) else {
            throw ModelingError("Paint size must be 256...8192 pixels on each side")
        }
        guard part.map({ (0...4095).contains($0) }) != false else { throw ModelingError("part must be 0...4095") }
        guard (1e-6...10).contains(resolvedHeightScale) else { throw ModelingError("heightScale must be 0.000001...10 m") }
        if let normalMap { guard !normalMap.isEmpty else { throw ModelingError("normalMap must name a texture") } }
        try base?.validate("base")
        let all = allLayers
        guard all.count <= Self.maximumLayers else { throw ModelingError("A document holds at most \(Self.maximumLayers) layers") }
        var names = Set<String>()
        var strokes = 0
        func check(_ layers: [PaintLayer], depth: Int) throws {
            guard depth <= Self.maximumDepth else { throw ModelingError("Groups nest at most \(Self.maximumDepth) deep") }
            for layer in layers {
                let place = "layer \(layer.name)"
                guard !layer.name.isEmpty, layer.name.utf8.count <= 64,
                      layer.name.allSatisfy({ $0.isLetter || $0.isNumber || "-_ .".contains($0) }) else {
                    throw ModelingError("Layer names are 1...64 letters, digits, spaces, dots, dashes or underscores: \(layer.name)")
                }
                guard names.insert(layer.name).inserted else { throw ModelingError("Two layers are named \(layer.name)") }
                guard (0...1).contains(layer.opacity ?? 1) else { throw ModelingError("\(place): opacity must be 0...1") }
                if let channels = layer.channels {
                    guard !channels.isEmpty, Set(channels).count == channels.count else {
                        throw ModelingError("\(place): channels must list each of \(PaintChannel.allCases.map(\.rawValue).joined(separator: ", ")) at most once")
                    }
                }
                for key in (layer.channelBlend ?? [:]).keys.sorted() where PaintChannel(rawValue: key) == nil {
                    throw ModelingError("\(place): channelBlend names \(key), not a channel")
                }
                switch layer.kind {
                case .paint:
                    guard layer.fill == nil, layer.layers == nil else { throw ModelingError("\(place): a paint layer has strokes, not fill or layers") }
                case .fill:
                    guard let fill = layer.fill else { throw ModelingError("\(place): a fill layer needs fill") }
                    guard layer.strokes == nil, layer.pixels == nil, layer.layers == nil else {
                        throw ModelingError("\(place): a fill layer has no strokes, pixels or layers")
                    }
                    try fill.validate(place)
                case .group:
                    guard layer.fill == nil, layer.strokes == nil, layer.pixels == nil else {
                        throw ModelingError("\(place): a group holds layers, not strokes or fill")
                    }
                    let modes = [layer.blend] + (layer.channelBlend ?? [:]).values.map { Optional($0) }
                    guard modes.allSatisfy({ $0 == nil || $0 == .normal }) else {
                        throw ModelingError("\(place): a group blends its layers straight into the stack below, so its blend must be normal")
                    }
                    try check(layer.layers ?? [], depth: depth + 1)
                }
                for (i, stroke) in (layer.strokes ?? []).enumerated() { try stroke.validate("\(place) stroke \(i)", onMask: false) }
                strokes += layer.strokes?.count ?? 0
                if let mask = layer.mask {
                    guard (0...1).contains(mask.base ?? 1) else { throw ModelingError("\(place): mask base must be 0...1") }
                    guard (mask.generators ?? []).count <= Self.maximumGenerators else {
                        throw ModelingError("\(place): a mask takes at most \(Self.maximumGenerators) generators")
                    }
                    for (i, generator) in (mask.generators ?? []).enumerated() { try generator.validate("\(place) mask generator \(i)") }
                    for (i, stroke) in (mask.strokes ?? []).enumerated() { try stroke.validate("\(place) mask stroke \(i)", onMask: true) }
                    strokes += mask.strokes?.count ?? 0
                    if let pixels = mask.pixels { try Self.checkFile(pixels, place) }
                }
                if let pixels = layer.pixels { try Self.checkFile(pixels, place) }
            }
        }
        try check(layers, depth: 0)
        guard strokes <= Self.maximumStrokes else { throw ModelingError("A document holds at most \(Self.maximumStrokes) strokes; flatten some layers") }
    }

    static func checkFile(_ name: String, _ place: String) throws {
        guard !name.isEmpty, !name.hasPrefix("/"), !name.contains(".."), name.hasSuffix(".tiles") else {
            throw ModelingError("\(place): pixels must be a .tiles file beside the document")
        }
    }
}
