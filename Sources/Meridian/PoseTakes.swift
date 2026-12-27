import Foundation

extension PoseStack {
    private enum CodingKeys: CodingKey { case layers, joints, constraints, bake, bakes, controlRig }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        layers = try fields.decodeIfPresent([PoseLayer].self, forKey: .layers)
        joints = try fields.decodeIfPresent([JointTrack].self, forKey: .joints)
        constraints = try fields.decodeIfPresent([PoseConstraint].self, forKey: .constraints)
        controlRig = try fields.decodeIfPresent(CharacterRig.self, forKey: .controlRig)
        let old = try fields.decodeIfPresent(PoseBake.self, forKey: .bake)
        let list = try fields.decodeIfPresent([PoseBake].self, forKey: .bakes)
        guard old == nil || list == nil else {
            throw DecodingError.dataCorruptedError(forKey: .bakes, in: fields, debugDescription: "Use either bake or bakes")
        }
        bakes = list ?? old.map { [$0] } ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encodeIfPresent(layers, forKey: .layers)
        try fields.encodeIfPresent(joints, forKey: .joints)
        try fields.encodeIfPresent(constraints, forKey: .constraints)
        try fields.encodeIfPresent(controlRig, forKey: .controlRig)
        if bakes.count == 1, bakes[0].title == "Bake" {
            try fields.encode(bakes[0], forKey: .bake)
        } else if !bakes.isEmpty {
            try fields.encode(bakes, forKey: .bakes)
        }
    }

    /// Closed ranges may intersect only on different joints. Muting never
    /// releases a reservation, so unmuting cannot steal another take's keys.
    func checkTake(_ name: String, from: Int, to: Int, joints: [String], replacing: Int? = nil) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.utf8.count <= 128 else {
            throw TrackError("Give a take name of 1...128 bytes")
        }
        let owned = Set(joints)
        for (i, other) in bakes.enumerated() where i != replacing {
            guard other.title != name else { throw TrackError("Pose take '\(name)' already exists") }
            if from <= other.to, other.from <= to, let joint = other.joints.first(where: { owned.contains($0.joint) }) {
                throw TrackError("Take '\(other.title)' already owns \(joint.joint) at tick \(max(from, other.from))")
            }
        }
    }

    public func bakeIndex(named name: String?) throws -> Int {
        if let name {
            guard let i = bakes.firstIndex(where: { $0.title == name }) else { throw TrackError("No pose take '\(name)'") }
            return i
        }
        guard bakes.count == 1 else { throw TrackError(bakes.isEmpty ? "No pose bake" : "Choose a pose take by name") }
        return 0
    }

    public func bakeTrack(for joint: String, at tick: Double) -> (take: Int, track: Int)? {
        for (i, bake) in bakes.enumerated() where bake.muted != true {
            if let j = bake.index(of: joint, at: tick) { return (i, j) }
        }
        return nil
    }

    public mutating func pruneBakeTracks() {
        for i in bakes.indices {
            bakes[i].joints.removeAll { $0.rotation == nil && $0.translation == nil && $0.scale == nil }
        }
        bakes.removeAll { $0.joints.isEmpty }
    }
}
