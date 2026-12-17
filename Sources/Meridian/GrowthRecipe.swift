import Foundation

/// A branching structure grown from a seed: trees, shrubs, roots, coral,
/// vines, antlers, lightning. A trunk grows first; each level then sprouts
/// children along every branch of the level before it. The wood is meshed
/// as one closed solid with smooth junctions, and leaves are placed on the
/// last level's twigs as a second part. The same recipe and seed give the
/// same model on every run and for any number of threads.
public struct GrowthRecipe: Codable, Sendable, Equatable {
    public static let maximumLevels = 6
    public static let maximumBranches = 40_000
    public static let maximumLeaves = 400_000

    public var seed: UInt32?
    public var trunk: GrowthTrunk?
    /// Branch generations, from the first branches off the trunk to the last twigs.
    public var levels: [GrowthLevel]?
    /// Roots: a level that grows from the base of the trunk.
    public var roots: GrowthLevel?
    /// A shape branches are cut back to.
    public var envelope: GrowthEnvelope?
    public var leaves: GrowthLeaves?
    public var bark: GrowthBark?
    /// Cell size of the wood mesh in metres. Wood is never thinner than 0.8 of it.
    public var detail: Float?
    /// Most triangles in the wood. Alone, the detail is chosen to fit. Default 150,000.
    public var triangleBudget: Int?
    /// Fillet at each junction, as a fraction of the child's radius. Default 0.6.
    public var junction: Float?
    /// Lighter copies to build as well, each a fraction of the full model's wood and leaf triangles.
    public var lod: [Float]?

    public init(trunk: GrowthTrunk? = nil, levels: [GrowthLevel]? = nil) {
        self.trunk = trunk
        self.levels = levels
    }

    static let fields: Set<String> = ["seed", "trunk", "levels", "roots", "envelope", "leaves", "bark", "detail",
                                      "triangleBudget", "junction", "lod"]
}

/// The first stem. Lengths are metres and angles radians.
public struct GrowthTrunk: Codable, Sendable, Equatable {
    public var length, radius, taper: Float?
    public var segments: Int?
    /// Which way the trunk starts, default straight up.
    public var direction: V3?
    /// How much each step turns at random, 0...2.
    public var randomness: Float?
    /// Downward pull, and upward pull toward the light, each 0...4.
    public var gravity, phototropism: Float?
    /// Widening at the foot: 0.5 makes the base half as wide again.
    public var flare: Float?
    /// Stems from the same foot, leaning apart by `spread` radians.
    public var count: Int?
    public var spread: Float?
    /// A path for the trunk instead of growing one, such as a vine along a wall.
    public var points: [V3]?

    public init() {}
    static let fields: Set<String> = ["length", "radius", "taper", "segments", "direction", "randomness", "gravity",
                                      "phototropism", "flare", "count", "spread", "points"]
}

/// One generation of branches, grown along every branch of the generation before.
public struct GrowthLevel: Codable, Sendable, Equatable {
    /// Children on each parent branch.
    public var count: Int?
    /// Where along the parent they sprout, 0 at its base and 1 at its tip.
    public var start, end: Float?
    /// Length as a fraction of the parent's, and how much shorter the children
    /// near the parent's tip are than those near its base, 0...1.
    public var length, falloff: Float?
    /// Base radius as a fraction of the parent's radius where it sprouts, and tip radius over base radius.
    public var radius, taper: Float?
    /// Angle from the parent's direction in radians.
    public var angle: Float?
    /// spiral (golden angle), alternate, opposite or whorl.
    public var arrangement: String?
    /// Children in each whorl.
    public var whorl: Int?
    public var segments: Int?
    public var randomness, gravity, phototropism: Float?
    /// Chance that each child grows at all, 0...1.
    public var chance: Float?

    public init() {}
    static let fields: Set<String> = ["count", "start", "end", "length", "falloff", "radius", "taper", "angle",
                                      "arrangement", "whorl", "segments", "randomness", "gravity", "phototropism", "chance"]
}

/// A shape branches may not grow out of. A branch stops where it leaves it,
/// and no child sprouts outside it.
public struct GrowthEnvelope: Codable, Sendable, Equatable {
    /// ellipsoid, cone (widest at the bottom), dome (widest at the top) or box.
    public var kind: String?
    public var center: V3?
    /// Full width, height and depth.
    public var size: V3?

    public init() {}
    static let fields: Set<String> = ["kind", "center", "size"]
}

/// Leaves on the last level's twigs, in their own material slot.
public struct GrowthLeaves: Codable, Sendable, Equatable {
    /// Leaves on each twig.
    public var count: Int?
    /// Length and width in metres.
    public var size: V2?
    /// Where along the twig leaves begin, 0...1.
    public var start: Float?
    /// Random change in size, 0...1.
    public var scatter: Float?
    /// How far leaves hang down, 0...1.
    public var droop: Float?
    /// How far shading normals are bent outward from the crown, 0...1.
    public var bend: Float?
    /// leaf (a folded blade), card (a flat quad for an alpha texture) or needle.
    public var shape: String?
    public var part: String?
    public var color: V3?
    public var roughness: Float?
    /// A texture set by name for the leaves' colour, normal and finish maps.
    public var material: String?
    /// Alpha test for a card's texture, 0...1.
    public var alphaCutoff: Float?

    public init() {}
    static let fields: Set<String> = ["count", "size", "start", "scatter", "droop", "bend", "shape", "part", "color",
                                      "roughness", "material", "alphaCutoff"]
}

/// The wood's material slot and how its texture coordinates repeat.
public struct GrowthBark: Codable, Sendable, Equatable {
    public var part: String?
    public var color: V3?
    public var roughness: Float?
    /// A texture set by name, such as one made by generateTexture.
    public var material: String?
    /// Metres one repeat of the texture covers around and along a branch.
    public var tile: V2?
    /// How far up a branch its bark eases out of its parent's, in the
    /// branch's radii at its base. 0 joins them with a hard seam. Default 2.5.
    public var blend: Float?

    public init() {}
    static let fields: Set<String> = ["part", "color", "roughness", "material", "tile", "blend"]
}

extension GrowthRecipe {
    /// Refuse any field a part of the recipe does not take, so a misspelling cannot pass silently.
    public static func check(_ json: [String: Any]) throws {
        func keys(_ object: Any?, _ allowed: Set<String>, _ name: String) throws {
            guard let object else { return }
            guard let dictionary = object as? [String: Any] else { throw ModelingError("\(name) must be an object") }
            for key in dictionary.keys.sorted() where !allowed.contains(key) {
                throw ModelingError("Unknown field \"\(key)\" in \(name). It takes: \(allowed.sorted().joined(separator: ", "))")
            }
        }
        try keys(json["trunk"], GrowthTrunk.fields, "trunk")
        try keys(json["roots"], GrowthLevel.fields, "roots")
        try keys(json["envelope"], GrowthEnvelope.fields, "envelope")
        try keys(json["leaves"], GrowthLeaves.fields, "leaves")
        try keys(json["bark"], GrowthBark.fields, "bark")
        if let levels = json["levels"] {
            guard let list = levels as? [Any] else { throw ModelingError("levels must be a list of level objects") }
            for (i, level) in list.enumerated() { try keys(level, GrowthLevel.fields, "levels[\(i)]") }
        }
    }
}
