import Foundation

/// A named input drives one output. Repeat a control for a compound expression,
/// or bind several controls to the same shape or joint.
public struct FaceBinding: Codable, Equatable, Sendable {
    public enum Axis: String, Codable, Sendable, CaseIterable {
        case yaw, pitch, roll

        var index: Int {
            switch self { case .yaw: 0; case .pitch: 1; case .roll: 2 }
        }
    }

    public var control: String
    /// A shape key by name on all meshes, or a specific node and target index.
    public var shape, node: String?
    public var target: Int?
    /// Local rotation from rest, in radians. Default axis is pitch.
    public var joint: String?
    public var axis: Axis?
    /// Delta at full activation. Defaults to 1 weight or 0.35 radians.
    public var gain: Double?

    public init(control: String, shape: String? = nil, node: String? = nil, target: Int? = nil,
                joint: String? = nil, axis: Axis? = nil, gain: Double? = nil) {
        self.control = control
        self.shape = shape
        self.node = node
        self.target = target
        self.joint = joint
        self.axis = axis
        self.gain = gain
    }
}

public struct FaceMorph: Encodable, Equatable, Sendable {
    public let node: String
    public let target: Int
    public let shape: String?
}

extension Model {
    /// PoseClip addresses mesh nodes by name. Exclude unnamed and shadowed nodes.
    public var faceMorphs: [FaceMorph] {
        guard let scene else { return [] }
        var seen = Set<String>(), result = [FaceMorph]()
        for i in scene.poses.indices {
            guard let node = scene.nodeNames[i], seen.insert(node).inserted, scene.poses[i].matrix == nil else { continue }
            for target in scene.poses[i].weights.indices {
                let names = scene.morphNames[i]
                let shape = names.indices.contains(target) && !names[target].isEmpty ? names[target] : nil
                result.append(FaceMorph(node: node, target: target, shape: shape))
            }
        }
        return result
    }
}

enum FaceChannel: Hashable {
    case morph(node: String, target: Int)
    case rotation(joint: String, axis: FaceBinding.Axis)
}

struct FaceOutput {
    let channel: FaceChannel
    let rest: Double
    let range: ClosedRange<Double>
    let shape: String?
    var inputs: [(control: String, gain: Double)] = []
}

extension Assets {
    /// Resolve at authoring time so a renamed or missing channel fails before any
    /// curves change. Also used when loading scenes and replacing a model.
    func resolveFace(_ map: [FaceBinding], on entity: Entity) throws -> [FaceOutput] {
        func fail(_ message: String) -> TrackError { TrackError("Face map on \(entity.id): \(message)") }
        guard (1...256).contains(map.count) else { throw fail("provide 1...256 bindings, or clear the map") }
        guard let model = models[entity.mesh], let scene = model.scene, let rig = scene.rig else {
            throw fail("model \(entity.mesh) needs a skin for authored clips")
        }
        let morphs = model.faceMorphs, keys = rigging.bindings[entity.mesh]?.keys ?? []
        var result = [FaceOutput](), indices = [FaceChannel: Int]()
        for binding in map {
            let control = binding.control
            guard FaceTake.validControl(control), control != "sil" else {
                throw fail("a control needs a trimmed, nonblank name of up to 128 characters other than 'sil'")
            }
            let gain = binding.gain ?? (binding.joint == nil ? 1 : 0.35)
            guard gain.isFinite, abs(gain) <= 10, gain != 0 else { throw fail("\(control) needs a nonzero gain within ±10") }
            func add(_ channel: FaceChannel, rest: Double, range: ClosedRange<Double>, shape: String? = nil) throws {
                if indices[channel] == nil {
                    indices[channel] = result.count
                    result.append(FaceOutput(channel: channel, rest: rest, range: range, shape: shape))
                }
                let i = indices[channel]!
                guard !result[i].inputs.contains(where: { $0.control == control }) else {
                    throw fail("\(control) drives the same output twice")
                }
                result[i].inputs.append((control, gain))
            }
            if let joint = binding.joint {
                guard binding.shape == nil, binding.node == nil, binding.target == nil,
                      let index = rig.byName[joint], scene.poses[rig.links[index].node].matrix == nil else {
                    throw fail("\(control) needs one rotatable joint, found '\(joint)'")
                }
                try add(.rotation(joint: joint, axis: binding.axis ?? .pitch), rest: 0, range: -Double.pi...Double.pi)
            } else {
                guard binding.axis == nil, (binding.shape != nil && binding.node == nil && binding.target == nil) ||
                      (binding.shape == nil && binding.node != nil && binding.target != nil) else {
                    throw fail("\(control) needs a shape, a node and target, or a joint")
                }
                let matches = morphs.filter { m in
                    if let shape = binding.shape { return m.shape == shape }
                    return m.node == binding.node && m.target == binding.target
                }
                guard !matches.isEmpty else {
                    throw fail("\(control) has no matching morph '\(binding.shape ?? binding.node ?? "")' on \(entity.mesh)")
                }
                for m in matches {
                    let index = scene.nodeNames.firstIndex(of: m.node)!
                    let key = keys.first { $0.name == m.shape }
                    let bounds = key.map { Double($0.range.lowerBound)...Double($0.range.upperBound) }
                    let rest = Double(scene.poses[index].weights[m.target])
                    try add(.morph(node: m.node, target: m.target), rest: rest, range: bounds ?? -1...1, shape: m.shape)
                }
            }
        }
        return result
    }
}

extension Game {
    public func setFaceMap(_ map: [FaceBinding]?, on id: String) throws {
        guard var entity = entities[id] else { throw SceneError.invalidEntity(id, reason: "does not exist") }
        entity.faceMap = map
        try upsert(entity)
    }
}
