import Foundation

extension Assets {
    /// Structural checks against the actor's own model. References to other
    /// entities are checked by the game, which knows the scene.
    func validatePoseStack(_ stack: PoseStack, on entity: Entity, span: ClosedRange<Double>? = nil) throws {
        func fail(_ text: String) -> TrackError { TrackError("Pose stack on \(entity.id): \(text)") }
        let layers = stack.layers ?? [], tracks = stack.joints ?? [], constraints = stack.constraints ?? []
        guard layers.count <= PoseStack.maximumLayers, tracks.count <= PoseStack.maximumJointTracks,
              constraints.count <= PoseStack.maximumConstraints else {
            throw fail("at most \(PoseStack.maximumLayers) layers, \(PoseStack.maximumJointTracks) joint tracks and \(PoseStack.maximumConstraints) constraints")
        }
        let model = models[entity.mesh], scene = model?.scene, rig = scene?.rig
        if stack.posesJoints && rig == nil { throw fail("layers, joint keys and joint constraints need a skinned model") }
        let range = span ?? -Curve.tickLimit...Curve.tickLimit
        if let controls = stack.controlRig, let rig {
            try controls.validate(on: rig, span: range)
        }
        guard stack.bakes.count <= PoseStack.maximumBakes else { throw fail("at most \(PoseStack.maximumBakes) pose takes") }
        for (index, bake) in stack.bakes.enumerated() {
            guard bake.from >= 0, bake.from <= bake.to, bake.to <= 1_000_000_000,
                  bake.to - bake.from <= Int(PoseClip.maximumTicks),
                  range.contains(Double(bake.from)), range.contains(Double(bake.to)) else {
                throw fail("invalid bake range \(bake.from)...\(bake.to)")
            }
            guard !bake.joints.isEmpty, bake.joints.allSatisfy({ $0.blend != .additive && $0.weight == nil }) else {
                throw fail("a bake needs unweighted override joint tracks")
            }
            try stack.checkTake(bake.title, from: bake.from, to: bake.to, joints: bake.joints.map(\.joint), replacing: index)
            try validatePoseStack(PoseStack(joints: bake.joints), on: entity, span: Double(bake.from)...Double(bake.to))
        }
        func unit(_ curve: Curve?, _ what: String) throws {
            guard let curve else { return }
            try PoseClip.check([curve], what, count: 1, span: range, range: 0...1, fail)
        }
        func joint(_ name: String, _ what: String) throws -> Int {
            guard let rig, let i = rig.byName[name] else { throw fail("\(what) names no joint '\(name)'") }
            return i
        }
        for (n, layer) in layers.enumerated() {
            guard let clip = scene?.clips.first(where: { $0.name == layer.clip }) else { throw fail("layer \(n) clip '\(layer.clip)' is not on \(entity.mesh)") }
            guard (-16...16).contains(layer.speed ?? 1), abs(layer.offset ?? 0) <= 1e6, (-1_000_000_000...1_000_000_000).contains(layer.start ?? 0) else {
                throw fail("layer \(n) needs speed in -16...16, |offset| ≤ 1e6 s and |start| ≤ 1e9 ticks")
            }
            if layer.inTick != nil || layer.outTick != nil || layer.blendIn != nil || layer.blendOut != nil
                || layer.endExclusive == true || layer.fadeFrom != nil || layer.fadeTo != nil {
                guard let first = layer.inTick, let last = layer.outTick,
                      range.contains(Double(first)), range.contains(Double(last)), first < last else {
                    throw fail("layer \(n) needs inTick < outTick on the owner's clock")
                }
                let rise = layer.blendIn ?? 0, fall = layer.blendOut ?? 0
                let a = layer.fadeFrom ?? first, b = layer.fadeTo ?? last
                guard (-1_000_000_000...first).contains(a), (last...1_000_000_000).contains(b) else {
                    throw fail("layer \(n) needs fadeFrom ≤ inTick and fadeTo ≥ outTick in ±1e9")
                }
                let length = b - a
                guard (0...length).contains(rise), (0...(length - rise)).contains(fall) else {
                    throw fail("layer \(n) blendIn and blendOut must be nonnegative and fit between inTick and outTick")
                }
            }
            if layer.trimFrom != nil || layer.trimTo != nil {
                let duration = clip.authored?.ticks ?? Double(clip.duration) * 60
                let from = layer.trimFrom ?? 0, to = layer.trimTo ?? duration
                // Avoid an unrepresentable cycle count when looping a near-zero span.
                guard from >= 0, to <= duration, to - from >= 1e-6 else {
                    throw fail("layer \(n) needs 0 ≤ trimFrom < trimTo ≤ \(duration) clip ticks with a span of at least 0.000001 tick")
                }
            }
            for name in layer.mask?.names ?? [] { _ = try joint(name, "layer \(n) mask") }
            guard layer.mask?.weights?.values.allSatisfy({ (0...1).contains($0) }) != false else { throw fail("layer \(n) mask weights must be 0...1") }
            try unit(layer.weight, "layer \(n) weight")
        }
        var keyed = Set<String>()
        for track in tracks {
            let i = try joint(track.joint, "joint track")
            guard keyed.insert(track.joint).inserted else { throw fail("joint \(track.joint) has two tracks") }
            guard scene?.poses[rig!.links[i].node].matrix == nil else { throw fail("joint \(track.joint) uses a fixed matrix") }
            guard track.rotation != nil || track.translation != nil || track.scale != nil else { throw fail("joint track \(track.joint) has no curves") }
            let additive = track.blend == .additive
            if let r = track.rotation {
                try PoseClip.check(r, "\(track.joint).rotation", span: range, range: -PoseClip.rotationLimit...PoseClip.rotationLimit, fail)
                try PoseClip.shareTicks(r, "\(track.joint).rotation", fail)
            }
            if let t = track.translation {
                try PoseClip.check(t, "\(track.joint).translation", span: range, range: -PoseClip.translationLimit...PoseClip.translationLimit, fail)
            }
            if let s = track.scale {
                try PoseClip.check(s, "\(track.joint).scale", span: range, range: additive ? 1e-4...1e4 : PoseClip.scaleRange, fail)
            }
            try unit(track.weight, "joint track \(track.joint) weight")
        }
        for (n, c) in constraints.enumerated() {
            let what = "constraint \(n) (\(c.kind.rawValue))"
            guard (1...64).contains(c.iterations ?? 16) else { throw fail("\(what) needs 1...64 iterations") }
            for v in [c.axis, c.up].compactMap({ $0 }) {
                guard v.x.isFinite && v.y.isFinite && v.z.isFinite, length(v) > 1e-6 else { throw fail("\(what) axes must be finite and nonzero") }
            }
            for t in c.targets {
                guard t.offset?.inWorld != false, t.turn.map({ $0.count == 3 && $0.allSatisfy { $0.isFinite && abs($0) <= 1000 } }) != false
                else { throw fail("\(what) target offset or turn is out of range") }
                if t.camera == true {
                    guard t.entity == nil, t.joint == nil else { throw fail("\(what) camera target can't also name an entity or joint") }
                } else if t.entity == nil, let name = t.joint {
                    _ = try joint(name, what)
                }
            }
            for limit in c.limits ?? [] {
                _ = try joint(limit.joint, what)
                guard limit.isValid else { throw fail("\(what) limit on \(limit.joint) needs ordered yaw, pitch and roll bounds within ±2π") }
            }
            try unit(c.influence, "\(what) influence")
            if let inverse = c.inverse {
                guard c.kind == .childOf else { throw fail("\(what) inverse is only valid for childOf constraints") }
                guard inverse.isValid else { throw fail("\(what) inverse offset, turn or scale is out of range") }
            }
            if let axes = c.axes {
                guard c.kind == .copyScale else { throw fail("\(what) axes is only valid for copyScale constraints") }
                guard axes.count == 3, axes.contains(true) else { throw fail("\(what) axes must be 3 booleans with at least one true") }
            }
            if c.min != nil || c.max != nil {
                guard c.kind == .limitLocation || c.kind == .limitScale else {
                    throw fail("\(what) min/max are only valid for limitLocation and limitScale constraints")
                }
            }
            if let floorOffset = c.floorOffset {
                guard c.kind == .floor else { throw fail("\(what) floorOffset is only valid for floor constraints") }
                guard floorOffset.isFinite, abs(floorOffset) <= 1e13 else { throw fail("\(what) floorOffset is out of range") }
            }
            if c.curve != nil {
                guard c.kind == .followPath || c.kind == .splineIK else {
                    throw fail("\(what) curve is only valid for followPath and splineIK constraints")
                }
            }
            if c.offset != nil || c.followCurve != nil || c.loop != nil {
                guard c.kind == .followPath else {
                    throw fail("\(what) offset, followCurve and loop are only valid for followPath constraints")
                }
            }
            if c.useX != nil || c.useY != nil || c.useZ != nil || c.invertX != nil || c.invertY != nil || c.invertZ != nil
                || c.useOffset != nil || c.ownerSpace != nil || c.targetSpace != nil {
                guard c.kind == .copyLocation || c.kind == .copyRotation else {
                    throw fail("\(what) useX/useY/useZ, invertX/invertY/invertZ, useOffset, ownerSpace and targetSpace are only valid for copyLocation and copyRotation constraints")
                }
            }
            if c.distance != nil || c.limitMode != nil {
                guard c.kind == .limitDistance else {
                    throw fail("\(what) distance and limitMode are only valid for limitDistance constraints")
                }
            }
            if c.trackAxis != nil {
                guard c.kind == .dampedTrack else {
                    throw fail("\(what) trackAxis is only valid for dampedTrack constraints")
                }
            }
            if c.restLength != nil || c.volumeMode != nil || c.volumeVariation != nil || c.bulgeMin != nil || c.bulgeMax != nil {
                guard c.kind == .stretchTo else {
                    throw fail("\(what) restLength, volumeMode, volumeVariation, bulgeMin and bulgeMax are only valid for stretchTo constraints")
                }
            }
            if c.chainLength != nil || c.evenDivisions != nil || c.yScaleMode != nil {
                guard c.kind == .splineIK else {
                    throw fail("\(what) chainLength, evenDivisions and yScaleMode are only valid for splineIK constraints")
                }
            }
            if c.scale != nil {
                guard c.kind == .childOf else { throw fail("\(what) scale channel toggle is only valid for childOf constraints") }
            }
            func checkWholeEntity(_ what: String, allowsSelfJoint: Bool = false) throws {
                if let name = c.joint {
                    _ = try joint(name, what)
                } else if entity.parent != nil || entity.collides {
                    throw fail("\(what) moves the whole entity, so it must be an unparented, non-colliding root")
                } else if !allowsSelfJoint, c.target?.entity == nil && c.target?.camera != true && c.target?.joint != nil {
                    throw fail("\(what) on the whole entity can't follow one of its own joints")
                }
            }
            switch c.kind {
            case .chain:
                guard let tip = c.joint, let base = c.root, c.target != nil else { throw fail("\(what) needs joint, root and target") }
                let end = try joint(tip, what), start = try joint(base, what)
                var i = rig!.links[end].parent, links = 1
                while i >= 0 && i != start { i = rig!.links[i].parent; links += 1 }
                guard i == start, links <= PoseConstraint.maximumChain else {
                    throw fail("\(what) root must be an ancestor of the joint within \(PoseConstraint.maximumChain) links")
                }
            case .aim:
                guard let name = c.joint, c.target != nil else { throw fail("\(what) needs joint and target") }
                _ = try joint(name, what)
            case .copyTransform:
                guard c.target != nil, c.position != false || c.rotation != false else { throw fail("\(what) needs a target and a channel") }
                try checkWholeEntity(what)
            case .limitRotation:
                guard !(c.limits ?? []).isEmpty else { throw fail("\(what) needs limits") }
            case .childOf:
                guard c.target != nil else { throw fail("\(what) needs a target") }
                guard c.position != false || c.rotation != false || c.scale != false else {
                    throw fail("\(what) needs at least one enabled channel (position, rotation or scale)")
                }
                try checkWholeEntity(what)
            case .copyScale:
                guard c.target != nil else { throw fail("\(what) needs a target") }
                try checkWholeEntity(what)
            case .limitLocation:
                guard c.min != nil || c.max != nil else { throw fail("\(what) needs min or max bounds") }
                let bound = c.joint != nil ? PoseClip.translationLimit : 1e13
                for (label, list) in [("min", c.min), ("max", c.max)] {
                    if let list {
                        guard list.count == 3, list.allSatisfy({ $0.isFinite && abs($0) <= bound }) else {
                            throw fail("\(what) \(label) must be 3 finite values within ±\(bound)")
                        }
                    }
                }
                if let lo = c.min, let hi = c.max, !zip(lo, hi).allSatisfy({ $0 <= $1 }) {
                    throw fail("\(what) min must be ≤ max on every axis")
                }
                try checkWholeEntity(what, allowsSelfJoint: true)
            case .limitScale:
                guard c.min != nil || c.max != nil else { throw fail("\(what) needs min or max bounds") }
                let high = c.joint != nil ? PoseClip.scaleRange.upperBound : 1e9
                for (label, list) in [("min", c.min), ("max", c.max)] {
                    if let list {
                        guard list.count == 3, list.allSatisfy({ $0.isFinite && $0 > 0 && $0 <= high }) else {
                            throw fail("\(what) \(label) must be 3 finite values in (0, \(high)]")
                        }
                    }
                }
                if let lo = c.min, let hi = c.max, !zip(lo, hi).allSatisfy({ $0 <= $1 }) {
                    throw fail("\(what) min must be ≤ max on every axis")
                }
                try checkWholeEntity(what, allowsSelfJoint: true)
            case .floor:
                try checkWholeEntity(what)
            case .followPath:
                guard let curveName = c.curve, !curveName.isEmpty else { throw fail("\(what) needs a curve shape name") }
                guard let recipe = shapes[curveName], let curveShape = recipe.curve, !curveShape.splines.isEmpty else {
                    throw fail("\(what) curve '\(curveName)' is not a curve shape asset")
                }
                if let offset = c.offset {
                    let offsetRange: ClosedRange<Double> = c.loop == true ? -1e6...1e6 : 0...1
                    try PoseClip.check([offset], "\(what) offset", count: 1, span: range, range: offsetRange, fail)
                }
                try checkWholeEntity(what)
            case .copyLocation, .copyRotation:
                guard c.target != nil else { throw fail("\(what) needs a target") }
                let ux = c.useX ?? true, uy = c.useY ?? true, uz = c.useZ ?? true
                guard ux || uy || uz else {
                    throw fail("\(what) requires at least one of useX, useY or useZ to be true")
                }
                try checkWholeEntity(what)
            case .limitDistance:
                guard c.target != nil else { throw fail("\(what) needs a target") }
                guard let dist = c.distance else { throw fail("\(what) needs distance (>= 0)") }
                guard dist.isFinite, dist >= 0, dist <= 1e13 else {
                    throw fail("\(what) distance (\(dist)) must be finite and within 0...1e13")
                }
                try checkWholeEntity(what)
            case .dampedTrack:
                guard c.target != nil else { throw fail("\(what) needs a target") }
                if let axisLabel = c.trackAxis {
                    guard PoseConstraint.cardinalAxis(axisLabel) != nil else {
                        throw fail("\(what) trackAxis '\(axisLabel)' is invalid; use one of +X, -X, +Y, -Y, +Z, -Z")
                    }
                }
                try checkWholeEntity(what)
            case .stretchTo:
                guard c.target != nil else { throw fail("\(what) needs a target") }
                if let rl = c.restLength {
                    guard rl.isFinite, rl > 0, rl <= 1e13 else {
                        throw fail("\(what) restLength (\(rl)) must be finite and within (0, 1e13]")
                    }
                }
                if let vv = c.volumeVariation {
                    guard vv.isFinite, vv >= 0, vv <= 100 else {
                        throw fail("\(what) volumeVariation (\(vv)) must be finite and within 0...100")
                    }
                }
                if let bMin = c.bulgeMin {
                    guard bMin.isFinite, bMin > 0, bMin <= 1e4 else {
                        throw fail("\(what) bulgeMin (\(bMin)) must be finite and within (0, 1e4]")
                    }
                }
                if let bMax = c.bulgeMax {
                    guard bMax.isFinite, bMax > 0, bMax <= 1e4 else {
                        throw fail("\(what) bulgeMax (\(bMax)) must be finite and within (0, 1e4]")
                    }
                }
                if let bMin = c.bulgeMin, let bMax = c.bulgeMax, bMin > bMax {
                    throw fail("\(what) bulgeMin (\(bMin)) must be <= bulgeMax (\(bMax))")
                }
                try checkWholeEntity(what)
            case .splineIK:
                guard let tip = c.joint else { throw fail("\(what) needs a tip joint") }
                let end = try joint(tip, what)
                let count = c.chainLength ?? 1
                guard (1...PoseConstraint.maximumSplineChain).contains(count) else {
                    throw fail("\(what) chainLength (\(count)) must be within 1...\(PoseConstraint.maximumSplineChain)")
                }
                guard let chain = PoseConstraint.ancestorChain(rig: rig!, tip: end, length: count) else {
                    var depth = 1, cur = rig!.links[end].parent
                    while cur >= 0 { depth += 1; cur = rig!.links[cur].parent }
                    throw fail("\(what) chainLength (\(count)) exceeds available ancestor chain depth (\(depth)) at joint '\(tip)'")
                }
                for link in chain {
                    let node = rig!.links[link].node
                    guard scene?.poses[node].matrix == nil else {
                        let jName = rig!.links[link].name ?? "node \(node)"
                        throw fail("\(what) joint '\(jName)' uses a fixed matrix")
                    }
                }
                guard let curveName = c.curve, !curveName.isEmpty else { throw fail("\(what) needs a curve shape name") }
                guard let recipe = shapes[curveName], let curveShape = recipe.curve, !curveShape.splines.isEmpty else {
                    throw fail("\(what) curve '\(curveName)' is not a curve shape asset")
                }
            }
        }
    }
}

extension Assets {
    /// Targets named by an entity's stack must exist, and a named joint must
    /// be on that entity's model. The owner may be about to replace itself.
    func validatePoseReferences(_ owner: Entity, in entities: [String: Entity]) throws {
        guard let stack = owner.poseStack else { return }
        try validatePoseReferences(stack, owner: owner, in: entities)
    }

    func validatePoseReferences(_ stack: PoseStack, owner: Entity, in entities: [String: Entity]) throws {
        for (n, c) in (stack.constraints ?? []).enumerated() {
            for target in c.targets {
                guard let id = target.entity else { continue }
                guard let other = id == owner.id ? owner : entities[id], id != owner.id || c.joint != nil else {
                    throw TrackError("Pose stack on \(owner.id): constraint \(n) target '\(id)' does not exist")
                }
                if let joint = target.joint, models[other.mesh]?.jointNames.contains(joint) != true {
                    throw TrackError("Pose stack on \(owner.id): constraint \(n) target \(id) has no joint '\(joint)'")
                }
            }
        }
    }
}
