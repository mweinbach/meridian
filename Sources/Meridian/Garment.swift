import Foundation

/// A body volume authored in model rest coordinates and carried by a named joint.
public struct GarmentCapsule: Codable, Equatable, Sendable {
    public var joint: String
    public var start, end: V3
    public var radius: Float

    public init(joint: String, start: V3, end: V3, radius: Float) {
        self.joint = joint
        self.start = start
        self.end = end
        self.radius = radius
    }

    var rest: CollisionCapsule { CollisionCapsule(start: start, end: end, radius: radius) }
}

/// A hanging band around the model's Y axis. The first part supplies the skin
/// samples. All selected layers share the same field, including trim and hardware.
public struct GarmentSettings: Codable, Equatable, Sendable {
    public var parts: [Int]
    public var pinY, hemY: Float
    /// XZ centre and outer selection radius, in model rest space.
    public var center: V2
    public var radius, maxDisplacement, stiffness, damping, windResponse: Float
    public var capsules: [GarmentCapsule]
    public var fabric: FabricSettings.Preset
    /// Opt in to rigid scene contacts and to contacts between non-neighbouring folds.
    public var collisions, selfCollision: Bool
    /// Larger layers yield to smaller ones. Equal layers are independent.
    public var contactLayer: Int
    /// Nil retains the original one-way cage projection.
    public var contactResponse: WearableResponse?
    /// Cut the wrap at this angle in radians from +Z towards +X. Nil closes the ring.
    public var openSeam: Float?
    /// Selected trim parts which should follow a single cage frame.
    public var rigidParts: [Int]

    public init(parts: [Int], pinY: Float, hemY: Float, center: V2 = .zero, radius: Float = 0.3,
                maxDisplacement: Float = 0.045, stiffness: Float = 0.55, damping: Float = 0.18,
                windResponse: Float = 1, capsules: [GarmentCapsule] = [], fabric: FabricSettings.Preset = .canvas,
                collisions: Bool = false, selfCollision: Bool = false, contactLayer: Int = 0,
                openSeam: Float? = nil, rigidParts: [Int] = [], contactResponse: WearableResponse? = nil) {
        self.parts = parts
        self.pinY = pinY
        self.hemY = hemY
        self.center = center
        self.radius = radius
        self.maxDisplacement = maxDisplacement
        self.stiffness = stiffness
        self.damping = damping
        self.windResponse = windResponse
        self.capsules = capsules
        self.fabric = fabric
        self.collisions = collisions
        self.selfCollision = selfCollision
        self.contactLayer = contactLayer
        self.contactResponse = contactResponse
        self.openSeam = openSeam
        self.rigidParts = rigidParts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(parts: try c.decode([Int].self, forKey: .parts),
                  pinY: try c.decode(Float.self, forKey: .pinY),
                  hemY: try c.decode(Float.self, forKey: .hemY))
        center = try c.decodeIfPresent(V2.self, forKey: .center) ?? center
        radius = try c.decodeIfPresent(Float.self, forKey: .radius) ?? radius
        maxDisplacement = try c.decodeIfPresent(Float.self, forKey: .maxDisplacement) ?? maxDisplacement
        stiffness = try c.decodeIfPresent(Float.self, forKey: .stiffness) ?? stiffness
        damping = try c.decodeIfPresent(Float.self, forKey: .damping) ?? damping
        windResponse = try c.decodeIfPresent(Float.self, forKey: .windResponse) ?? windResponse
        capsules = try c.decodeIfPresent([GarmentCapsule].self, forKey: .capsules) ?? capsules
        fabric = try c.decodeIfPresent(FabricSettings.Preset.self, forKey: .fabric) ?? fabric
        collisions = try c.decodeIfPresent(Bool.self, forKey: .collisions) ?? collisions
        selfCollision = try c.decodeIfPresent(Bool.self, forKey: .selfCollision) ?? selfCollision
        contactLayer = try c.decodeIfPresent(Int.self, forKey: .contactLayer) ?? contactLayer
        contactResponse = try c.decodeIfPresent(WearableResponse.self, forKey: .contactResponse)
        openSeam = try c.decodeIfPresent(Float.self, forKey: .openSeam)
        rigidParts = try c.decodeIfPresent([Int].self, forKey: .rigidParts) ?? rigidParts
    }

    /// Checks the part indices, driver band, material limits and contact joints.
    public func valid(for model: Model?) -> Bool {
        guard let model, let driver = parts.first, parts.count <= model.parts.count,
              parts.allSatisfy(model.parts.indices.contains), Set(parts).count == parts.count,
              rigidParts.count < parts.count, Set(rigidParts).count == rigidParts.count,
              Set(rigidParts).isSubset(of: parts.dropFirst()), (0...15).contains(contactLayer),
              contactResponse?.isValid != false, abs(openSeam ?? 0) <= .pi,
              abs(pinY) <= 1e6, abs(hemY) <= 1e6, pinY - hemY >= 0.0001,
              abs(center.x) <= 1e6, abs(center.y) <= 1e6, (0.0001...1e6).contains(radius),
              maxDisplacement > 0, maxDisplacement <= min(radius, pinY - hemY),
              (0...1).contains(stiffness), (0...1).contains(damping), (0...4).contains(windResponse),
              capsules.count <= 16, capsules.allSatisfy({ $0.rest.isValid && model.jointNames.contains($0.joint) })
        else { return false }
        let cell = (pinY - hemY) / Float(GarmentRig.spans)
        for part in rigidParts {
            guard model.parts[part].mesh.vertices.contains(where: {
                let p = $0.position
                return p.y < pinY && p.y > hemY - cell && containsXZ(p)
            }) else { return false }
        }
        return model.parts[driver].mesh.vertices.contains {
            let p = $0.position
            return p.y >= hemY && p.y < pinY && containsXZ(p)
        }
    }

    func containsXZ(_ p: V3) -> Bool {
        let x = p.x - center.x, z = p.z - center.y
        return x * x + z * z <= radius * radius
    }
}
