import Foundation

/// Transfer a source model's looping clip onto a skinned target. Explicit joint
/// names take precedence over exact matches, then common humanoid aliases.
public struct Retarget: Codable, Sendable, Hashable {
    public var source: String
    public var clip: String
    public var bones: [String: String]
    /// Blend from the target's authored rest pose to the transferred pose.
    public var weight: Float
    /// Apply the source skeleton's displacement within the current loop.
    /// Without it the root keeps only its vertical offset, so a cycle plays in place.
    public var rootMotion: Bool

    public init(source: String, clip: String, bones: [String: String] = [:], weight: Float = 1,
                rootMotion: Bool = false) {
        self.source = source
        self.clip = clip
        self.bones = bones
        self.weight = weight
        self.rootMotion = rootMotion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(source: c.decode(String.self, forKey: .source), clip: c.decode(String.self, forKey: .clip),
                      bones: c.decodeIfPresent([String: String].self, forKey: .bones) ?? [:],
                      weight: c.decodeIfPresent(Float.self, forKey: .weight) ?? 1,
                      rootMotion: c.decodeIfPresent(Bool.self, forKey: .rootMotion) ?? false)
    }

    public var isValid: Bool {
        func named(_ s: String) -> Bool { s.contains { !$0.isWhitespace } }
        return named(source) && named(clip) && (0...1).contains(weight)
            && bones.allSatisfy { named($0.key) && named($0.value) }
            && Set(bones.values).count == bones.count
    }
}

extension Model {
    /// Addressable skin joints, in parent-before-child order. Unnamed and
    /// duplicate joints receive stable names so they can be mapped explicitly.
    public var jointNames: [String] { scene?.rig?.names ?? [] }

    public func validateRetarget(_ binding: Retarget, from source: Model) throws {
        _ = try RetargetPose(binding, source: source, target: self)
    }

    /// Sample in seconds. Invalid bindings, times or singular poses return rest,
    /// matching the behavior of `parts(animation:time:)`.
    public func parts(retarget binding: Retarget, from source: Model, time: Float) -> [Part] {
        guard time.isFinite, binding.weight > 0 else { return parts }
        return (try? RetargetPose(binding, source: source, target: self).sample(time, rest: parts)) ?? parts
    }
}

/// The union of active skins and the intermediate nodes that drive them. The
/// compact hierarchy is independent of mesh order and glTF joint palette order.
struct GLTFRig: Sendable {
    struct Link: Sendable {
        let node, parent: Int
        let world: GLTFAffine
        let name, alias: String?
    }

    let links: [Link]
    let names: [String]
    let byName, byAlias: [String: Int]
    let plans = RetargetPlans()

    init(nodes: [GLTFDocument.Node], order: [Int], parent: [Int], poses: [GLTFPose], joints: Set<Int>) {
        var required = joints
        for i in order.reversed() where required.contains(i) && parent[i] >= 0 { required.insert(parent[i]) }
        var links: [Link] = [], names: [String] = []
        var byName: [String: Int] = [:], byAlias: [String: Int] = [:]
        var indices = Array(repeating: -1, count: nodes.count)
        var suffixes: [String: Int] = [:]
        links.reserveCapacity(required.count)
        names.reserveCapacity(joints.count)
        for node in order where required.contains(node) {
            let index = links.count
            indices[node] = index
            let p = parent[node] < 0 ? -1 : indices[parent[node]]
            let local = poses[node].transform
            let world = p < 0 ? local : links[p].world.applied(to: local)
            var name: String?, alias: String?
            if joints.contains(node) {
                let raw = nodes[node].name ?? ""
                let named = raw.contains { !$0.isWhitespace }
                let stem = named ? raw : "Joint \(node)"
                var unique = stem
                while byName[unique] != nil {
                    suffixes[stem, default: 1] += 1
                    unique = "\(stem) #\(suffixes[stem]!)"
                }
                name = unique
                names.append(unique)
                byName[unique] = index
                if named {
                    let key = Self.canonical(raw)
                    if !key.isEmpty {
                        alias = key
                        // Never guess between two joints of the same semantic type.
                        byAlias[key] = byAlias[key] == nil ? index : -1
                    }
                }
            }
            links.append(Link(node: node, parent: p, world: world, name: name, alias: alias))
        }
        self.links = links
        self.names = names
        self.byName = byName
        self.byAlias = byAlias
    }

    private static func canonical(_ name: String) -> String {
        let leaf = name.split(whereSeparator: { ":|/".contains($0) }).last ?? name[...]
        var key = leaf.lowercased().filter { $0.isLetter || $0.isNumber }
        for prefix in ["mixamorig", "bip001", "bip01", "jbip", "def"] where key.hasPrefix(prefix) {
            key.removeFirst(prefix.count)
            break
        }
        var side = ""
        if key.hasPrefix("left") { side = "l"; key.removeFirst(4) }
        else if key.hasPrefix("right") { side = "r"; key.removeFirst(5) }
        else if key.hasSuffix("left") { side = "l"; key.removeLast(4) }
        else if key.hasSuffix("right") { side = "r"; key.removeLast(5) }
        else if let last = key.last, last == "l" || last == "r", limb(String(key.dropLast())) != nil {
            side = String(last); key.removeLast()
        } else if let first = key.first, first == "l" || first == "r", limb(String(key.dropFirst())) != nil {
            side = String(first); key.removeFirst()
        }
        if let joint = limb(key) { return side + joint }
        switch key {
        case "hip", "hips", "pelvis": return "hips"
        case "spine", "spine01", "spine001", "lowerback": return "spine"
        case "spine1", "spine02", "spine002", "chest": return "chest"
        case "spine2", "spine03", "spine003", "upperchest": return "upperchest"
        case "neck01": return "neck"
        default: return side + key
        }
    }

    private static func limb(_ key: String) -> String? {
        switch key {
        case "clavicle", "collar", "shoulder": "shoulder"
        case "upperarm", "arm", "humerus": "arm"
        case "lowerarm", "forearm", "elbow": "forearm"
        case "hand", "wrist": "hand"
        case "upperleg", "upleg", "thigh", "femur": "thigh"
        case "lowerleg", "leg", "calf", "knee", "shin": "shin"
        case "foot", "ankle": "foot"
        case "toebase", "toe", "toes", "ball": "toe"
        default: nil
        }
    }
}
