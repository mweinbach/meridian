import Foundation

/// The sculpting brushes. See `Docs/Sculpting.md` for what each is for.
public enum SculptBrush: String, Codable, CaseIterable, Sendable {
    /// Raise along the direction the area faces.
    case draw
    /// Raise a narrow ridge, or with `invert` a narrow cut, from the surface as it was.
    case drawSharp
    /// Add material up to a plane just above the area.
    case clay
    /// The same with a square tip turned along the stroke.
    case clayStrips
    /// Raise to one fixed height per stroke, with a flat top.
    case layer
    /// Move every vertex along its own normal.
    case inflate
    /// Swell the area like a ball pushed up from inside.
    case blob
    /// Cut a sharp valley and pull its sides together; `invert` makes a ridge.
    case crease
    case smooth
    /// Move both ways onto the area's plane.
    case flatten
    /// Raise only what is below the area's plane.
    case fill
    /// Lower only what is above the area's plane.
    case scrape
    /// Draw vertices toward the stroke; `invert` spreads them.
    case pinch
    /// Drag what was under the first sample along with the stroke.
    case grab
    /// Drag as through an elastic solid.
    case elastic
    /// Pull material out along the path.
    case snakeHook
    /// Push along the surface in the direction of the stroke.
    case nudge
    /// Smear what was under the first sample along the surface.
    case thumb
    /// Turn the area about its normal as the stroke travels.
    case twist
    /// Paint the mask; `invert` erases it.
    case mask
    /// Paint a face group; `invert` paints group 0.
    case group
    /// Return toward the sculpt's saved base.
    case restore
    /// Only refine, coarsen and flip triangles under dynamic topology without moving the surface.
    case simplify
    /// Local deterministic XPBD cloth brush with stretch/bend relaxation and pinch/drag folding.
    case cloth

    /// Works on what the first sample covered, and follows the last sample.
    public var isCaptured: Bool { [.grab, .elastic, .thumb, .twist].contains(self) }
    /// Adds height, so one stroke can be held to one depth.
    var isDisplacing: Bool { [.draw, .drawSharp, .layer, .inflate, .blob, .crease, .clay, .clayStrips].contains(self) }
    /// Leaves positions alone.
    public var isPainting: Bool { self == .mask || self == .group }
    /// A dab adds a set amount whatever the surface is like, so two dabs do twice what one does. The other
    /// brushes head for a plane or follow the pointer, and a second dab finds less left to do.
    var addsUp: Bool { [.draw, .drawSharp, .layer, .inflate, .blob, .crease, .mask].contains(self) }
    /// Brushes that build up by nature add up within a stroke unless told otherwise.
    public var accumulates: Bool { self == .clay || self == .clayStrips }
    /// Brushes whose working plane or displacement direction follows pen tilt.
    var usesTilt: Bool { [.draw, .drawSharp, .clay, .clayStrips, .flatten, .fill, .scrape, .crease].contains(self) }
    /// Depth of one pass at full strength, as a share of the radius.
    var depth: Float {
        switch self {
        case .draw, .inflate, .blob: 0.5
        case .drawSharp, .crease: 0.4
        case .clay, .clayStrips, .layer: 0.25
        default: 0
        }
    }
}

/// A texture that shapes a brush: white works fully, black not at all.
public struct SculptAlpha: Codable, Sendable, Equatable {
    /// How a stamp is turned about the direction it faces. `travel` points
    /// the top of the picture along the stroke (falling back to pen tilt or
    /// `fixed` on the first dab). `tilt` points the top of the picture along
    /// pen tilt.
    public enum Rotation: String, Codable, Sendable, CaseIterable { case travel, fixed, random, tilt }

    /// Name the caller resolves to a `Texture2D`.
    public var texture: String
    public var rotation: Rotation
    /// Extra turn of the stamp in radians, counterclockwise seen from outside.
    public var angle: Float
    public var seed: UInt64
    /// Repeat the texture every so many meters over the object instead of
    /// stamping it, projected along the three axes and blended by the normal.
    public var tile: Float?
    /// The gray that leaves the surface where it is, 0...0.95. Darker values push the other way.
    public var middle: Float

    public init(texture: String, rotation: Rotation = .fixed, angle: Float = 0, seed: UInt64 = 0, tile: Float? = nil, middle: Float = 0) {
        self.texture = texture
        self.rotation = rotation
        self.angle = angle
        self.seed = seed
        self.tile = tile
        self.middle = middle
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case texture, rotation, angle, seed, tile, middle }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "alpha")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(texture: try c.decode(String.self, forKey: .texture),
                  rotation: try StrictKeys.optionalChoice(Rotation.self, in: c, forKey: .rotation, as: "alpha rotation") ?? .fixed,
                  angle: try c.decodeIfPresent(Float.self, forKey: .angle) ?? 0,
                  seed: try c.decodeIfPresent(UInt64.self, forKey: .seed) ?? 0,
                  tile: try c.decodeIfPresent(Float.self, forKey: .tile),
                  middle: try c.decodeIfPresent(Float.self, forKey: .middle) ?? 0)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(texture, forKey: .texture)
        if rotation != .fixed { try c.encode(rotation, forKey: .rotation) }
        if angle != 0 { try c.encode(angle, forKey: .angle) }
        if seed != 0 { try c.encode(seed, forKey: .seed) }
        try c.encodeIfPresent(tile, forKey: .tile)
        if middle != 0 { try c.encode(middle, forKey: .middle) }
    }

    public func validate() throws {
        guard !texture.isEmpty else { throw ModelingError("alpha needs the name of a texture") }
        guard abs(angle) <= 1000 else { throw ModelingError("alpha angle must be within ±1000 radians") }
        guard tile.map({ (1e-6...1e6).contains($0) }) != false else { throw ModelingError("alpha tile must be 0.000001...1000000 m") }
        guard (0...0.95).contains(middle) else { throw ModelingError("alpha middle must be 0...0.95") }
    }
}

/// One brush stroke on a sculpt, complete: the same strokes on the same
/// sculpt give the same bytes, whether drawn live or replayed from a file.
public struct SculptStroke: Codable, Sendable, Equatable {
    public var brush: SculptBrush
    /// Where the stroke goes and how wide, strong and dense it is.
    public var stroke: BrushStroke
    /// Work the other way: cut instead of raise, spread instead of pinch, erase instead of mask.
    public var invert = false
    /// How far one pass at full strength goes, as a share of the radius,
    /// 0...2. Nil is the brush's own: 0.5 for draw, inflate and blob, 0.4 for
    /// drawSharp and crease, 0.25 for clay, clayStrips and layer. For flatten,
    /// fill and scrape it lowers the plane into the surface; nil is 0.
    public var depth: Float?
    /// How strongly `crease`, `blob` and `snakeHook` gather the surface
    /// toward the stroke, 0...1. Nil is 0.5 for crease and 0 for the others.
    public var pinch: Float?
    /// `elastic`: 0 lets the solid squash, 1 keeps its volume. Nil is 1.
    public var volume: Float?
    /// `twist`: radians turned for each radius the stroke travels, at full strength, ±6.3. Nil is 1.
    public var turn: Float?
    /// `group`: the group to paint. Nil takes the lowest number above those in use.
    public var group: Int32?
    /// Smooth under the brush after each dab, 0...1.
    public var autosmooth: Float = 0
    /// Whether passing over the same place again within one stroke goes deeper.
    /// Nil is true for clay and clayStrips and false for the other brushes that add height.
    public var accumulate: Bool?
    /// Leave surface that faces away from the brush alone, such as the back of a thin part.
    public var frontOnly = false
    /// Reach only what is connected to the point under the brush within its radius.
    public var connected = false
    /// Change only the face group under the first dab. Its outline stays where it is.
    public var sameGroup = false
    /// Keep open borders where they are.
    public var holdBorders = false
    /// Change only the vertices whose faces are all in these groups; the
    /// `group` brush repaints only faces in them. Nil works every group.
    /// This is how a viewer that hides groups keeps a stroke off them.
    public var groups: [Int32]?
    public var alpha: SculptAlpha?
    /// How strongly pen tilt leans the brush plane on directional brushes, 0...1. Nil is 1.
    public var tiltStrength: Float?
    /// Dynamic topology settings for this stroke. Nil leaves topology fixed.
    public var detail: SculptDetail?

    public init(_ brush: SculptBrush, _ stroke: BrushStroke, invert: Bool = false, depth: Float? = nil, pinch: Float? = nil,
                autosmooth: Float = 0, accumulate: Bool? = nil, frontOnly: Bool = false, connected: Bool = false,
                group: Int32? = nil, alpha: SculptAlpha? = nil, detail: SculptDetail? = nil) {
        self.brush = brush
        self.stroke = stroke
        self.invert = invert
        self.depth = depth
        self.pinch = pinch
        self.autosmooth = autosmooth
        self.accumulate = accumulate
        self.frontOnly = frontOnly
        self.connected = connected
        self.group = group
        self.alpha = alpha
        self.detail = detail
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case brush, stroke, invert, depth, pinch, volume, turn, group, autosmooth, accumulate
        case frontOnly, connected, sameGroup, holdBorders, groups, alpha, tiltStrength, detail
    }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "sculpt stroke")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try StrictKeys.choice(SculptBrush.self, in: c, forKey: .brush, as: "brush"), try c.decode(BrushStroke.self, forKey: .stroke))
        invert = try c.decodeIfPresent(Bool.self, forKey: .invert) ?? false
        depth = try c.decodeIfPresent(Float.self, forKey: .depth)
        pinch = try c.decodeIfPresent(Float.self, forKey: .pinch)
        volume = try c.decodeIfPresent(Float.self, forKey: .volume)
        turn = try c.decodeIfPresent(Float.self, forKey: .turn)
        group = try c.decodeIfPresent(Int32.self, forKey: .group)
        autosmooth = try c.decodeIfPresent(Float.self, forKey: .autosmooth) ?? 0
        accumulate = try c.decodeIfPresent(Bool.self, forKey: .accumulate)
        frontOnly = try c.decodeIfPresent(Bool.self, forKey: .frontOnly) ?? false
        connected = try c.decodeIfPresent(Bool.self, forKey: .connected) ?? false
        sameGroup = try c.decodeIfPresent(Bool.self, forKey: .sameGroup) ?? false
        holdBorders = try c.decodeIfPresent(Bool.self, forKey: .holdBorders) ?? false
        groups = try c.decodeIfPresent([Int32].self, forKey: .groups)
        alpha = try c.decodeIfPresent(SculptAlpha.self, forKey: .alpha)
        tiltStrength = try c.decodeIfPresent(Float.self, forKey: .tiltStrength)
        detail = try c.decodeIfPresent(SculptDetail.self, forKey: .detail)
    }

    /// Settings at their defaults are left out.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(brush, forKey: .brush)
        try c.encode(stroke, forKey: .stroke)
        try c.encodeIfPresent(depth, forKey: .depth)
        try c.encodeIfPresent(pinch, forKey: .pinch)
        try c.encodeIfPresent(volume, forKey: .volume)
        try c.encodeIfPresent(turn, forKey: .turn)
        try c.encodeIfPresent(group, forKey: .group)
        if autosmooth != 0 { try c.encode(autosmooth, forKey: .autosmooth) }
        try c.encodeIfPresent(accumulate, forKey: .accumulate)
        for (value, key) in [(invert, CodingKeys.invert), (frontOnly, .frontOnly), (connected, .connected), (sameGroup, .sameGroup), (holdBorders, .holdBorders)]
        where value { try c.encode(true, forKey: key) }
        try c.encodeIfPresent(groups, forKey: .groups)
        try c.encodeIfPresent(alpha, forKey: .alpha)
        try c.encodeIfPresent(tiltStrength, forKey: .tiltStrength)
        try c.encodeIfPresent(detail, forKey: .detail)
    }

    public func validate() throws {
        try stroke.validate()
        guard depth.map({ (0...2).contains($0) }) != false else { throw ModelingError("depth must be 0...2 radii") }
        guard pinch.map({ (0...1).contains($0) }) != false else { throw ModelingError("pinch must be 0...1") }
        guard volume.map({ (0...1).contains($0) }) != false else { throw ModelingError("volume must be 0...1") }
        guard turn.map({ abs($0) <= 6.3 }) != false else { throw ModelingError("turn must be within ±6.3 radians per radius") }
        guard (0...1).contains(autosmooth) else { throw ModelingError("autosmooth must be 0...1") }
        guard group.map({ $0 >= 0 }) != false else { throw ModelingError("group must be 0 or more") }
        guard groups.map({ !$0.isEmpty && $0.allSatisfy { (0...1_048_575).contains($0) } }) != false else {
            throw ModelingError("groups must name at least one group, each 0...1048575")
        }
        guard tiltStrength.map({ (0...1).contains($0) }) != false else { throw ModelingError("tiltStrength must be 0...1") }
        try alpha?.validate()
        try detail?.validate()
    }
}
