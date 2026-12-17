import Foundation

/// Left and right counterparts of a rig across the model's YZ plane. A joint
/// without a counterpart mirrors onto itself. For joint j and its mirror m,
/// C = (S W_j S)⁻¹ W_m relates their rest frames, where S flips x and W is the
/// rest orientation in model space. A turn δ in j's axes becomes C⁻¹ (S δ S) C
/// in m's axes, which is exact for any rig whose parents mirror to parents.
struct RigMirror {
    let rig: GLTFRig
    let counterpart: [Int]
    private let correction: [TrackRotation]
    private let rest: [D3]

    init(_ scene: GLTFScene) throws {
        guard let rig = scene.rig else { throw TrackError("Mirroring needs a skinned model") }
        self.rig = rig
        let pairs = rig.links.indices.map { i in
            rig.links[i].name.flatMap { Self.counterpart(of: $0, in: rig.byName) } ?? i
        }
        let world = rig.links.map { TrackRotation($0.world.decomposed.rotation).normalized }
        counterpart = pairs
        correction = rig.links.indices.map { i in (Self.reflect(world[i]).conjugate * world[pairs[i]]).normalized }
        rest = rig.links.map { D3(scene.poses[$0.node].translation) }
    }

    /// S q S for S = diag(-1, 1, 1): the reflected rotation is again proper.
    static func reflect(_ q: TrackRotation) -> TrackRotation { TrackRotation(w: q.w, x: q.x, y: -q.y, z: -q.z) }

    static let words = [("Left", "Right"), ("left", "right"), ("LEFT", "RIGHT")]
    static let suffixes = [(".L", ".R"), ("_L", "_R"), (".l", ".r"), ("_l", "_r"), ("-L", "-R"), (" L", " R")]
    static let prefixes = [("L_", "R_"), ("l_", "r_"), ("L.", "R."), ("l.", "r.")]

    /// The joint whose name swaps one left/right token, if the rig has it.
    static func counterpart(of name: String, in names: [String: Int]) -> Int? {
        var candidates: [String] = []
        for (a, b) in words + words.map({ ($1, $0) }) where name.contains(a) {
            candidates.append(name.replacingOccurrences(of: a, with: b))
        }
        for (a, b) in suffixes + suffixes.map({ ($1, $0) }) where name.hasSuffix(a) { candidates.append(String(name.dropLast(a.count)) + b) }
        for (a, b) in prefixes + prefixes.map({ ($1, $0) }) where name.hasPrefix(a) { candidates.append(b + String(name.dropFirst(a.count))) }
        return candidates.lazy.compactMap { names[$0] }.first
    }

    func name(_ joint: String) -> String {
        guard let i = rig.byName[joint] else { return joint }
        return rig.links[counterpart[i]].name ?? joint
    }

    /// Mirror of a turn keyed on link i, expressed for its counterpart.
    func turn(_ q: TrackRotation, of i: Int) -> TrackRotation {
        let c = correction[i]
        return (c.conjugate * Self.reflect(q) * c).normalized
    }

    /// The linear part of the translation map, and the counterpart's rest
    /// translation it is measured from: τ' = M (t + τ) - t'.
    func translation(of i: Int) -> (map: (D3) -> D3, rest: D3, mirroredRest: D3) {
        let p = rig.links[i].parent
        let c = p < 0 ? TrackRotation.identity : correction[p]
        return ({ c.conjugate.rotate(D3(-$0.x, $0.y, $0.z)) }, rest[i], rest[counterpart[i]])
    }

    func offset(_ offset: JointOffset, of i: Int) -> JointOffset {
        let (map, t, t2) = translation(of: i)
        let moved = map(t + D3(offset.translation[0], offset.translation[1], offset.translation[2])) - t2
        return JointOffset(rotation: turn(offset.turn, of: i).angles, translation: [moved.x, moved.y, moved.z], scale: offset.scale)
    }
}

extension Game {
    /// Swap a pose to the other side: each joint takes its counterpart's
    /// mirrored offset. Joints at rest whose counterpart moves are included.
    public func mirroredPose(_ offsets: [String: JointOffset], model key: String) throws -> [String: JointOffset] {
        guard let scene = assets.models[key]?.scene else { throw TrackError("Model \(key) has no skin") }
        let mirror = try RigMirror(scene)
        var result: [String: JointOffset] = [:]
        for name in offsets.keys.sorted() {
            guard let i = mirror.rig.byName[name] else { throw TrackError("No joint named '\(name)'") }
            let other = mirror.rig.links[mirror.counterpart[i]].name ?? name
            result[other] = mirror.offset(offsets[name]!, of: i)
            if result[name] == nil, offsets[other] == nil, let j = mirror.rig.byName[other] {
                result[name] = mirror.offset(JointOffset(), of: j)
            }
        }
        return result
    }

    /// Store a left/right mirror of an authored clip under a new name.
    @discardableResult
    public func mirrorClip(_ name: String, as target: String) throws -> PoseClip {
        guard let clip = assets.poseClips[name] else { throw SceneError.missingAsset(name) }
        guard let scene = assets.models[clip.model]?.scene else { throw TrackError("Model \(clip.model) has no skin") }
        let mirrored = try clip.mirrored(RigMirror(scene), nodes: scene.nodeNames)
        try setPoseClip(mirrored, named: target)
        return mirrored
    }
}

extension PoseClip {
    func mirrored(_ mirror: RigMirror, nodes: [String?]) throws -> PoseClip {
        var clip = self
        clip.joints = try joints.map { entry in
            guard let i = mirror.rig.byName[entry.joint] else { throw TrackError("No joint named '\(entry.joint)'") }
            var out = entry
            out.joint = mirror.name(entry.joint)
            if var r = entry.rotation {
                for k in r[0].keys.indices {
                    let q = TrackRotation(yaw: r[0].keys[k].value, pitch: r[1].keys[k].value, roll: r[2].keys[k].value)
                    let angles = mirror.turn(q, of: i).angles
                    for c in 0..<3 { r[c].keys[k].value = angles[c] }
                }
                out.rotation = r
            }
            if let t = entry.translation { out.translation = Self.mirrorTranslation(t, mirror.translation(of: i)) }
            return out
        }.sorted { $0.joint < $1.joint }
        let names = Dictionary(nodes.enumerated().compactMap { $0.element.map { ($0, $0) } }, uniquingKeysWith: { a, _ in a })
        clip.morphs = morphs?.map { morph in
            var m = morph
            let words = RigMirror.words + RigMirror.words.map { ($1, $0) }
            if let swapped = words.lazy.map({ morph.node.replacingOccurrences(of: $0.0, with: $0.1) }).first(where: { $0 != morph.node && names[$0] != nil }) {
                m.node = swapped
            }
            return m
        }
        if let root = rootMotion { clip.rootMotion?.joint = mirror.name(root.joint) }
        return clip
    }

    /// Keys at the union of the channels' ticks. Values map exactly; explicit
    /// handles map too when all three channels carry them at that key.
    static func mirrorTranslation(_ curves: [Curve], _ map: (map: (D3) -> D3, rest: D3, mirroredRest: D3)) -> [Curve] {
        let ticks = Array(Set(curves.flatMap { $0.keys.map(\.tick) })).sorted()
        var out = curves.map { Curve(keys: [], before: $0.before, after: $0.after) }
        for tick in ticks {
            let keys = curves.map { c in c.keys.first { $0.tick == tick } }
            let value = map.map(map.rest + D3(curves.map { $0.value(at: tick) })) - map.mirroredRest
            func handle(_ pick: (CurveKey) -> CurveHandle?) -> [CurveHandle]? {
                let hs = keys.map { $0.flatMap(pick) }
                guard let first = hs[0], hs.allSatisfy({ $0?.ticks == first.ticks }) else { return nil }
                let v = map.map(D3(hs.map { $0!.value })) - map.map(D3(0, 0, 0))
                return (0..<3).map { CurveHandle(ticks: first.ticks, value: v[$0]) }
            }
            let lead = keys.compactMap { $0 }.first!
            let inH = handle(\.inHandle), outH = handle(\.outHandle)
            for c in 0..<3 {
                out[c].keys.append(CurveKey(tick: tick, value: value[c], interpolation: lead.interpolation, easing: lead.easing,
                                            handleMode: inH == nil && outH == nil ? nil : lead.handleMode,
                                            inHandle: inH?[c], outHandle: outH?[c]))
            }
        }
        return out
    }
}
