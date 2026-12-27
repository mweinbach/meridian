import Foundation

/// A local-space capsule. Equal endpoints give a sphere. Attach these to the
/// groom's frame to keep guide curves outside the head, neck or shoulders.
public struct CollisionCapsule: Codable, Equatable, Sendable {
    public var start, end: V3
    public var radius: Float

    public init(start: V3, end: V3, radius: Float) {
        self.start = start
        self.end = end
        self.radius = radius
    }

    var isValid: Bool {
        length(start) <= 1e6 && length(end) <= 1e6 && (0.00001...1e6).contains(radius)
    }

    func project(_ point: V3, padding: Float) -> V3 {
        let line = end - start
        let t = saturate(dot(point - start, line) / max(1e-20, dot(line, line)))
        let center = start + t * line, delta = point - center
        let r = radius + padding, squared = dot(delta, delta)
        if squared >= r * r { return point }
        return center + (squared > 1e-16 ? delta / squared.squareRoot() : V3(1, 0, 0)) * r
    }
}

public typealias HairCapsule = CollisionCapsule

public struct HairSettings: Codable, Equatable, Sendable {
    public var stiffness, damping, gravity, windResponse: Float
    public var capsules: [HairCapsule]
    public var collisions, clothCollisions: Bool
    /// Applies to free guides only. Nil keeps legacy projection.
    public var contactResponse: WearableResponse?

    public init(stiffness: Float = 0.52, damping: Float = 0.18, gravity: Float = 1, windResponse: Float = 1,
                capsules: [HairCapsule] = [], collisions: Bool = false, clothCollisions: Bool = false,
                contactResponse: WearableResponse? = nil) {
        self.stiffness = stiffness
        self.damping = damping
        self.gravity = gravity
        self.windResponse = windResponse
        self.capsules = capsules
        self.collisions = collisions
        self.clothCollisions = clothCollisions
        self.contactResponse = contactResponse
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        stiffness = try c.decodeIfPresent(Float.self, forKey: .stiffness) ?? stiffness
        damping = try c.decodeIfPresent(Float.self, forKey: .damping) ?? damping
        gravity = try c.decodeIfPresent(Float.self, forKey: .gravity) ?? gravity
        windResponse = try c.decodeIfPresent(Float.self, forKey: .windResponse) ?? windResponse
        capsules = try c.decodeIfPresent([HairCapsule].self, forKey: .capsules) ?? capsules
        collisions = try c.decodeIfPresent(Bool.self, forKey: .collisions) ?? collisions
        clothCollisions = try c.decodeIfPresent(Bool.self, forKey: .clothCollisions) ?? clothCollisions
        contactResponse = try c.decodeIfPresent(WearableResponse.self, forKey: .contactResponse)
    }

    var isValid: Bool {
        (0...1).contains(stiffness) && (0...1).contains(damping) && (0...4).contains(gravity)
            && (0...4).contains(windResponse) && contactResponse?.isValid != false
            && capsules.count <= 16 && capsules.allSatisfy(\.isValid)
    }
}

/// Bind data is shared by every instance of a groom. Each lock simulates one
/// guide, but near shots keep all seven closed, tapered fibres. Rendering a
/// distant lock only pays to bend and upload its one or three wider fibres.
final class GroomRig {
    static let spans = 6
    static let knots = spans + 1
    let rest: Mesh
    let recipe: ShapeRecipe
    let ringCount, fiberSize: Int
    let points: [V3]
    let lengths: [Float]
    private var reduced: [Int: Mesh] = [:]

    var binding: HairBinding {
        HairBinding(points: points, lengths: lengths, anchorHeight: recipe.height * 0.5,
                    radius: recipe.thickness * 0.46, locks: nil)
    }

    init(_ recipe: ShapeRecipe, _ mesh: Mesh) {
        rest = mesh
        self.recipe = recipe
        let spans = recipe.hairSpans
        ringCount = spans + 1
        let pitch = Groom.verticesPerFiber(spans: spans)
        fiberSize = pitch
        var points: [V3] = [], lengths: [Float] = []
        points.reserveCapacity(recipe.segments * Self.knots)
        lengths.reserveCapacity(points.capacity)
        for lock in 0..<recipe.segments {
            let first = lock * Groom.fibers * pitch
            func center(_ ring: Int) -> V3 {
                if ring >= spans { return mesh.vertices[first + pitch - 1].position }
                let start = first + ring * (Groom.sides + 1) + (ring == 0 ? 0 : Groom.sides)
                var sum = V3.zero
                for j in 0..<Groom.sides { sum += mesh.vertices[start + j].position }
                return sum / Float(Groom.sides)
            }
            for i in 0...Self.spans {
                let f = Float(spans * i) / Float(Self.spans)
                let a = Int(f)
                let point = mix(center(a), center(a + 1), f - Float(a))
                lengths.append(i == 0 ? 0 : length(point - points.last!))
                points.append(point)
            }
        }
        self.points = points
        self.lengths = lengths
    }

    func detail(for entity: Entity, eye: D3, fovY: Float) -> Int {
        let angularSize = rest.radius * entity.scale.max() / max(0.001, Float((entity.position - eye).norm) * tanf(fovY * 0.5))
        return angularSize > 0.047 ? Groom.fibers : (angularSize > 0.014 ? 3 : 1)
    }

    func ring(_ local: Int) -> Int {
        if local <= 2 * Groom.sides { return 0 }
        return min(ringCount - 1, (local - Groom.sides) / (Groom.sides + 1))
    }

    func geometry(fibers: Int) -> Mesh {
        guard fibers < Groom.fibers else { return rest }
        if let cached = reduced[fibers] { return cached }
        let choices = fibers == 1 ? [0] : [1, 3, 5]
        let indexCount = rest.indices.count / (recipe.segments * Groom.fibers)
        var vertices: [Vertex] = [], indices: [UInt32] = []
        vertices.reserveCapacity(fibers * recipe.segments * fiberSize)
        indices.reserveCapacity(fibers * recipe.segments * indexCount)
        for lock in 0..<recipe.segments {
            for slot in choices {
                let fiber = lock * Groom.fibers + slot
                let start = fiber * fiberSize, base = vertices.count
                for i in 0..<fiberSize {
                    var vertex = rest.vertices[start + i]
                    let ring = ring(i)
                    if ring < ringCount - 1 {
                        let first = start + ring * (Groom.sides + 1) + (ring == 0 ? 0 : Groom.sides)
                        // Use the matching side vertex for cap duplicates. This
                        // leaves the cap watertight and preserves its flat normal.
                        let side = i < 2 * Groom.sides + 1 && i > Groom.sides ? start + i - Groom.sides - 1 : start + i
                        let n = rest.vertices[side].normal
                        let diameter = length(rest.vertices[first].position - rest.vertices[first + 2].position)
                        vertex.position += n * (diameter * (fibers == 1 ? 0.98 : 0.27))
                    }
                    vertices.append(vertex)
                }
                for i in 0..<indexCount {
                    indices.append(UInt32(base) + (rest.indices[fiber * indexCount + i] - UInt32(start)))
                }
            }
        }
        let mesh = Mesh(vertices: vertices, indices: indices)
        reduced[fibers] = mesh
        return mesh
    }
}
