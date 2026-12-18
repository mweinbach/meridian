import Foundation

/// One joint's weights over the cage, listing only the vertices it moves.
public struct JointWeights: Codable, Sendable, Equatable {
    public var joint: String
    /// Cage vertex indices, ascending.
    public var vertices: [Int]
    /// One positive weight per listed vertex.
    public var weights: [Float]

    public init(joint: String, vertices: [Int], weights: [Float]) {
        self.joint = joint
        self.vertices = vertices
        self.weights = weights
    }
}

/// A named displacement of cage vertices, applied before skinning.
public struct ShapeKey: Codable, Sendable, Equatable {
    public static let valueLimit: Float = 10
    public var name: String
    /// Cage vertices the key moves, ascending, with one offset each in meters
    /// from the base cage.
    public var vertices: [Int]
    public var offsets: [V3]
    /// Resting value, default 0. Entities and tracks can override it.
    public var value: Float?
    /// Another key this one is measured from: at value 1 it adds its own
    /// offsets less that key's. Default the base cage.
    public var relativeTo: String?
    /// Slider range, default 0...1, within ±10.
    public var minimum, maximum: Float?

    public init(name: String, vertices: [Int] = [], offsets: [V3] = [], value: Float? = nil, relativeTo: String? = nil,
                minimum: Float? = nil, maximum: Float? = nil) {
        self.name = name
        self.vertices = vertices
        self.offsets = offsets
        self.value = value
        self.relativeTo = relativeTo
        self.minimum = minimum
        self.maximum = maximum
    }

    public var range: ClosedRange<Float> { (minimum ?? 0)...(maximum ?? 1) }
}

/// A shape skinned to a skeleton. The result is a model asset under the
/// binding's own name that poses like an imported skinned model.
///
/// Weights and shape keys index the cage: the shape's polygon mesh after its
/// stack, less any `subdivide` entries at the end. Those trailing levels
/// interpolate weights and key offsets by the Catmull-Clark rules, then the
/// surface is skinned.
public struct SkinBinding: Codable, Sendable, Equatable {
    public enum Skinning: String, Codable, Sendable, CaseIterable { case linear, dualQuaternion }
    public static let maximumInfluences = 4
    public static let maximumKeys = 256
    public static let maximumCount = 1024

    public var shape, skeleton: String
    /// Cage vertex count the weights and keys were authored against.
    public var vertices: Int
    /// Sorted by joint name; joints without weights are absent.
    public var weights: [JointWeights]
    public var keys: [ShapeKey]?
    /// Default linear. Dual quaternion keeps volume through twists; a pose
    /// with scale falls back to linear.
    public var skinning: Skinning?

    public init(shape: String, skeleton: String, vertices: Int, weights: [JointWeights] = [], keys: [ShapeKey]? = nil,
                skinning: Skinning? = nil) {
        self.shape = shape
        self.skeleton = skeleton
        self.vertices = vertices
        self.weights = weights
        self.keys = keys
        self.skinning = skinning
    }

    func validate(name: String, skeleton rig: Skeleton, cage: PolyMesh) throws {
        func fail(_ reason: String) -> ModelingError { ModelingError("Binding \(name): \(reason)") }
        guard vertices == cage.vertexCount else {
            throw fail("weights were authored for a cage of \(vertices) vertices; shape \(shape) has \(cage.vertexCount)")
        }
        func ascending(_ list: [Int]) -> Bool {
            list.first.map { $0 >= 0 } != false && list.last.map { $0 < vertices } != false && zip(list, list.dropFirst()).allSatisfy { $0 < $1 }
        }
        var seen = Set<String>()
        for group in weights {
            guard rig.index(of: group.joint) != nil else { throw fail("skeleton \(skeleton) has no joint '\(group.joint)'") }
            guard seen.insert(group.joint).inserted else { throw fail("joint '\(group.joint)' is listed twice") }
            guard group.vertices.count == group.weights.count, ascending(group.vertices),
                  group.weights.allSatisfy({ $0 > 0 && $0 <= 1e6 }) else {
                throw fail("weights of '\(group.joint)' need ascending cage vertices and one positive value each")
            }
        }
        let keys = keys ?? []
        guard keys.count <= Self.maximumKeys else { throw fail("at most \(Self.maximumKeys) shape keys") }
        var names = Set<String>()
        for key in keys {
            guard key.name.contains(where: { !$0.isWhitespace }), key.name.count <= 160, names.insert(key.name).inserted else {
                throw fail("shape key names are unique, non-empty and at most 160 characters")
            }
            guard key.vertices.count == key.offsets.count, ascending(key.vertices),
                  key.offsets.allSatisfy({ $0.within(1e6) }) else {
                throw fail("shape key '\(key.name)' needs ascending cage vertices and one finite offset each")
            }
            let range = key.range, limit = ShapeKey.valueLimit
            guard range.lowerBound >= -limit, range.upperBound <= limit, range.contains(key.value ?? 0) else {
                throw fail("shape key '\(key.name)' needs minimum ≤ value ≤ maximum within ±\(limit)")
            }
        }
        for key in keys {
            guard let base = key.relativeTo else { continue }
            guard base != key.name, let other = keys.first(where: { $0.name == base }), other.relativeTo == nil else {
                throw fail("shape key '\(key.name)' must be relative to another key that is itself relative to the base")
            }
        }
    }

    /// Displacement of every cage vertex at value 1, less the key it is relative to.
    func delta(of key: ShapeKey) -> [V3] {
        var delta = [V3](repeating: .zero, count: vertices)
        for (v, offset) in zip(key.vertices, key.offsets) { delta[v] = offset }
        if let base = key.relativeTo, let other = keys?.first(where: { $0.name == base }) {
            for (v, offset) in zip(other.vertices, other.offsets) { delta[v] -= offset }
        }
        return delta
    }
}

extension ShapeRecipe {
    /// Edits that build the cage: the stack without the `subdivide` or `multires` entries at its end.
    public var cageEditCount: Int {
        var count = edits?.count ?? 0
        while count > 0, let edit = edits?[count - 1], edit.kind == "subdivide" || edit.kind == "multires" { count -= 1 }
        return count
    }
}
