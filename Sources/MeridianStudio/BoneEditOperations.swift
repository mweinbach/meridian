#if os(macOS)
import Foundation
import Meridian

/// Every rest-pose skeleton edit calls the shared `SkeletonEditing` and
/// `Game.renameJoint` / `Game.removeJoint` engine functions inside `edit { }`.
extension Editor {
    // MARK: Selection

    func clickEditJoint(_ name: String?, mode select: SelectMode) {
        guard var mode = boneEditing else { return }
        guard let name else {
            if select == .replace {
                mode.joints = []
                mode.active = nil
                boneEdit = mode
            }
            return
        }
        switch select {
        case .replace:
            mode.joints = [name]
            mode.active = name
        case .extend:
            if mode.active == name {
                mode.joints.remove(name)
                mode.active = mode.joints.sorted().first
            } else {
                mode.joints.insert(name)
                mode.active = name
            }
        case .toggle:
            if mode.joints.remove(name) == nil {
                mode.joints.insert(name)
                mode.active = mode.active ?? name
            } else if mode.active == name {
                mode.active = mode.joints.sorted().first
            }
        }
        boneEdit = mode
    }

    func selectEditJoints(_ names: [String], mode select: SelectMode, active: String? = nil) {
        guard var mode = boneEditing else { return }
        let chosen = Set(names)
        switch select {
        case .replace: mode.joints = chosen
        case .extend: mode.joints.formUnion(chosen)
        case .toggle: mode.joints.subtract(chosen)
        }
        if let active, mode.joints.contains(active) {
            mode.active = active
        } else if mode.active.map({ !mode.joints.contains($0) }) ?? true {
            mode.active = names.last(where: mode.joints.contains) ?? mode.joints.sorted().first
        }
        boneEdit = mode
    }

    func selectAllEditJoints() {
        guard let skeleton = boneEditSkeleton() else { return }
        let names = skeleton.joints.map(\.name)
        selectEditJoints(names, mode: .replace, active: boneEdit?.active ?? names.first)
    }

    func frameEditJoints() {
        guard let rig = boneEditRig(), let mode = boneEditing else { return }
        let names = mode.joints.isEmpty ? rig.names : mode.joints.sorted()
        let points = names.compactMap { rig[$0] }.flatMap { [$0.head, $0.tail] }
        guard let first = points.first else { return }
        let low = points.reduce(first) { pointwiseMin($0, $1) }
        let high = points.reduce(first) { pointwiseMax($0, $1) }
        let center = (low + high) / 2
        let span = high - low
        let radius = max(0.15, Float((span * span).sum().squareRoot() / 2))
        var camera = game.camera
        if camera.isOrthographic { camera.orthographicHeight = max(0.5, radius * 2.8) }
        camera.position = center - D3(camera.forward * max(0.5, radius * 1.4 / sinf(camera.fovY * 0.5)))
        navigate(camera)
    }

    private func pruneEditSelection(_ mode: inout BoneEditMode, to skeleton: Skeleton) {
        let valid = Set(skeleton.joints.map(\.name))
        mode.joints.formIntersection(valid)
        if let active = mode.active, !valid.contains(active) { mode.active = mode.joints.sorted().first }
        if let hover = mode.hover, !valid.contains(hover) { mode.hover = nil }
    }

    // MARK: Modal gestures

    private func makeEditSession(kind: BoneEditTransformKind, names: [String], active: String,
                                 at pointer: V2, constraint: Constraint, dragging: Bool,
                                 mode: BoneEditMode, skeleton: Skeleton) -> BoneEditSession {
        let pose = boneEditModelPose()
        let frames = skeleton.restFrames
        let heads = skeleton.restPositions
        let chosen = Set(names)
        var startHeads: [String: V3] = [:]
        var mirrorPairs: [String: String] = [:]
        var mirrorStarts: [String: V3] = [:]
        var startRotations: [String: Quaternion] = [:]
        var startAxes: [String: D3] = [:]
        for name in names.sorted() {
            guard let i = skeleton.index(of: name) else { continue }
            startHeads[name] = heads[i]
            startRotations[name] = skeleton.joints[i].rotation ?? .identity
            let y = frames[i].y
            let yLen = length(y)
            let unitY = yLen > 1e-8 ? y / yLen : V3(0, 1, 0)
            startAxes[name] = D3(unitY)
            if mode.mirror, let twin = Skeleton.mirroredName(name), twin != name, !chosen.contains(twin),
               let ti = skeleton.index(of: twin) {
                mirrorPairs[name] = twin
                mirrorStarts[twin] = heads[ti]
            }
        }
        let activeHead = startHeads[active] ?? .zero
        let pivot = pose.position + pose.rotation(D3(activeHead) * pose.scale)
        return BoneEditSession(kind: kind, constraint: constraint, startHeads: startHeads,
                               mirrorHeads: mirrorPairs, mirrorStartHeads: mirrorStarts,
                               startRotations: startRotations, startAxes: startAxes,
                               pivot: pivot, entityPose: pose, active: active,
                               anchor: pointer, pointer: pointer, dragging: dragging,
                               childrenFollow: mode.childrenFollow)
    }

    @discardableResult
    func beginBoneEditMove(at pointer: V2, constraint: Constraint = .free, dragging: Bool = false) -> Bool {
        guard var mode = boneEditing, mode.session == nil, let skeleton = boneEditSkeleton() else { return false }
        let names = mode.joints.filter { skeleton.index(of: $0) != nil }.sorted()
        guard let active = mode.active.flatMap({ names.contains($0) ? $0 : nil }) ?? names.first else { return false }
        finishGesture()
        beginGesture()
        guard pending != nil else { return false }
        mode.session = makeEditSession(kind: .move, names: names, active: active, at: pointer,
                                       constraint: constraint, dragging: dragging, mode: mode, skeleton: skeleton)
        mode.press = nil
        boneEdit = mode
        return true
    }

    @discardableResult
    func beginBoneEditExtrude(at pointer: V2, named: String? = nil) -> Bool {
        guard var mode = boneEditing, mode.session == nil, let skeleton = boneEditSkeleton() else { return false }
        let parent = mode.active.flatMap { skeleton.index(of: $0) != nil ? $0 : nil }
        let baseName = parent.map { "\($0).tip" } ?? "Bone"
        let newName = named ?? skeleton.uniqueJointName(baseName)
        let origin: V3
        if let parent, let pi = skeleton.index(of: parent) {
            origin = skeleton.restPositions[pi]
        } else {
            origin = .zero
        }
        finishGesture()
        beginGesture()
        guard pending != nil else { return false }
        let added = SkeletonJoint(name: newName, parent: parent)
        edit { try $0.editSkeleton(mode.skeleton) { try $0.add(added, head: origin) } }
        guard pending != nil, let updated = game.skeletons[mode.skeleton] else { return false }
        mode.joints = [newName]
        mode.active = newName
        mode.session = makeEditSession(kind: .extrude, names: [newName], active: newName, at: pointer,
                                       constraint: .free, dragging: false, mode: mode, skeleton: updated)
        mode.press = nil
        boneEdit = mode
        return true
    }

    @discardableResult
    func beginBoneEditRoll(at pointer: V2, dragging: Bool = false) -> Bool {
        guard var mode = boneEditing, mode.session == nil, let skeleton = boneEditSkeleton() else { return false }
        let names = mode.joints.filter { skeleton.index(of: $0) != nil }.sorted()
        guard let active = mode.active.flatMap({ names.contains($0) ? $0 : nil }) ?? names.first else { return false }
        finishGesture()
        beginGesture()
        guard pending != nil else { return false }
        mode.session = makeEditSession(kind: .roll, names: names, active: active, at: pointer,
                                       constraint: .free, dragging: dragging, mode: mode, skeleton: skeleton)
        mode.press = nil
        boneEdit = mode
        return true
    }

    func driveBoneEditSession(to pointer: V2, view: ViewRays) {
        guard var mode = boneEditing, var session = mode.session else { return }
        session.pointer = pointer
        mode.session = session
        boneEdit = mode
        applyBoneEditSession(view: view)
    }

    func applyBoneEditSession(view: ViewRays) {
        guard let mode = boneEditing, let session = mode.session, pending != nil else { return }
        let skeletonKey = mode.skeleton
        switch session.kind {
        case .move, .extrude:
            let delta = session.modelDelta(view: view)
            let mirroredDelta = V3(-delta.x, delta.y, delta.z)
            let follow = session.childrenFollow
            edit { game in
                try game.editSkeleton(skeletonKey) { skeleton in
                    let ordered = skeleton.joints.map(\.name)
                    for name in ordered where session.startHeads[name] != nil {
                        let target = session.startHeads[name]! + delta
                        try skeleton.move(name, head: target, childrenFollow: follow)
                    }
                    for name in ordered {
                        guard let twin = session.mirrorHeads[name],
                              let start = session.mirrorStartHeads[twin] else { continue }
                        try skeleton.move(twin, head: start + mirroredDelta, childrenFollow: follow)
                    }
                }
            }
        case .roll:
            let angle = session.rollAngle(view: view)
            let spin = Quaternion(axis: D3(0, 1, 0), angle: angle)
            let follow = session.childrenFollow
            edit { game in
                try game.editSkeleton(skeletonKey) { skeleton in
                    for name in skeleton.joints.map(\.name) {
                        guard let base = session.startRotations[name] else { continue }
                        let next = (base * spin).normalized ?? base
                        try skeleton.move(name, rotation: next, childrenFollow: follow)
                    }
                }
            }
        }
    }

    func boneEditSessionKey(_ text: String, shift: Bool, view: ViewRays) -> ModalOutcome {
        guard var mode = boneEditing, var session = mode.session else { return .ignored }
        let outcome = session.key(text, shift: shift)
        switch outcome {
        case .confirm: confirmBoneEditSession()
        case .cancel: cancelBoneEditSession()
        case .ignored: break
        case .handled:
            mode.session = session
            boneEdit = mode
            applyBoneEditSession(view: view)
        }
        return outcome
    }

    func confirmBoneEditSession() {
        guard var mode = boneEdit, let session = mode.session else { return }
        mode.session = nil
        boneEdit = mode
        let target = session.startHeads.count == 1 ? PoseLane.short(session.active) : "\(session.startHeads.count) joints"
        finishGesture(label: "\(session.kind.rawValue) \(target)")
    }

    func cancelBoneEditSession() {
        guard var mode = boneEdit, mode.session != nil || mode.press != nil else { return }
        let had = mode.session != nil
        mode.session = nil
        mode.press = nil
        boneEdit = mode
        if had { finishGesture(cancel: true) }
        if var refreshed = boneEdit, let skeleton = game.skeletons[refreshed.skeleton] {
            pruneEditSelection(&refreshed, to: skeleton)
            boneEdit = refreshed
        }
    }

    // MARK: Direct commands (panel buttons & hotkeys)

    /// Add/extrude a new child joint from the active joint (or a root when none
    /// is selected), selecting it immediately.
    @discardableResult
    func extrudeEditJoint(offset: V3? = nil, named: String? = nil) -> String? {
        guard var mode = boneEditing, let skeleton = boneEditSkeleton() else { return nil }
        let parent = mode.active.flatMap { skeleton.index(of: $0) != nil ? $0 : nil }
        let newName = named ?? skeleton.uniqueJointName(parent.map { "\($0).tip" } ?? "Bone")
        let head: V3
        if let parent, let pi = skeleton.index(of: parent) {
            let rf = skeleton.restFrames[pi]
            let step: V3
            if let offset {
                step = offset
            } else {
                let yLen = length(rf.y)
                let up = yLen > 1e-8 ? rf.y / yLen : V3(0, 1, 0)
                step = up * 0.25
            }
            head = rf.position + step
        } else {
            head = offset ?? .zero
        }
        let added = SkeletonJoint(name: newName, parent: parent)
        edit("Extrude joint \(newName)") { try $0.editSkeleton(mode.skeleton) { try $0.add(added, head: head) } }
        guard game.skeletons[mode.skeleton]?.index(of: newName) != nil else { return nil }
        mode.joints = [newName]
        mode.active = newName
        boneEdit = mode
        return newName
    }

    /// Move `name`'s head to a model-space position. When X-mirror is enabled,
    /// moves its `.L`/`.R` counterpart to `(-x, y, z)` in the same undo step.
    func moveEditJoint(_ name: String, to head: V3, childrenFollow: Bool? = nil) {
        guard let mode = boneEditing else { return }
        let follow = childrenFollow ?? mode.childrenFollow
        let mirror = mode.mirror
        edit("Move joint \(name)") { game in
            try game.editSkeleton(mode.skeleton) { skeleton in
                try skeleton.move(name, head: head, childrenFollow: follow)
                if mirror, let twin = Skeleton.mirroredName(name), twin != name, skeleton.index(of: twin) != nil {
                    try skeleton.move(twin, head: V3(-head.x, head.y, head.z), childrenFollow: follow)
                }
            }
        }
    }

    /// Split the active (or named) bone into two segments at its midpoint.
    @discardableResult
    func subdivideEditJoint(_ name: String? = nil, named newName: String? = nil) -> String? {
        guard var mode = boneEditing, let target = name ?? mode.active else { return nil }
        var created: String?
        edit("Subdivide bone \(target)") { game in
            try game.editSkeleton(mode.skeleton) { skeleton in
                created = try skeleton.subdivide(target, named: newName)
            }
        }
        if let created, game.skeletons[mode.skeleton]?.index(of: created) != nil {
            mode.joints = [created]
            mode.active = created
            boneEdit = mode
        }
        return created
    }

    /// Roll the active (or named) joint about its local +Y bone axis by `radians`.
    func rollEditJoint(_ name: String? = nil, by radians: Double) {
        guard let mode = boneEditing, let target = name ?? mode.active else { return }
        let follow = mode.childrenFollow
        edit("Roll joint \(target)") { game in
            try game.editSkeleton(mode.skeleton) { try $0.roll(target, by: radians, childrenFollow: follow) }
        }
    }

    /// Reparent all selected joints except the active joint under the active joint.
    func reparentEditJoints() {
        guard let mode = boneEditing, let parent = mode.active else { return }
        let children = mode.joints.filter { $0 != parent }.sorted()
        guard !children.isEmpty else {
            message = "Select at least two joints: the last-selected active joint becomes the parent."
            return
        }
        edit("Parent \(children.count == 1 ? children[0] : "\(children.count) joints")") { game in
            try game.editSkeleton(mode.skeleton) { skeleton in
                for child in children { try skeleton.reparent(child, to: parent) }
            }
        }
    }

    /// Reparent one joint to `parent` (or nil to make it a root).
    func reparentEditJoint(_ name: String, to parent: String?) {
        guard let mode = boneEditing else { return }
        edit(parent == nil ? "Unparent \(name)" : "Parent \(name) to \(parent!)") { game in
            try game.editSkeleton(mode.skeleton) { try $0.reparent(name, to: parent) }
        }
    }

    /// Clear the parent of every selected joint, making each a root in place.
    func unparentEditJoints() {
        guard let mode = boneEditing else { return }
        let targets = mode.joints.sorted()
        guard !targets.isEmpty else { return }
        edit("Unparent \(targets.count == 1 ? targets[0] : "\(targets.count) joints")") { game in
            try game.editSkeleton(mode.skeleton) { skeleton in
                for target in targets { try skeleton.reparent(target, to: nil) }
            }
        }
    }

    /// Remove every selected joint (children and weights go to each joint's parent).
    func deleteEditJoints() {
        guard var mode = boneEditing, let skeleton = boneEditSkeleton() else { return }
        let order = Dictionary(uniqueKeysWithValues: skeleton.joints.enumerated().map { ($0.element.name, $0.offset) })
        // Remove deeper joints first so parent removal transfers cleanly.
        let targets = mode.joints.filter { order[$0] != nil }.sorted { order[$0]! > order[$1]! }
        guard !targets.isEmpty else { return }
        edit("Delete \(targets.count == 1 ? targets[0] : "\(targets.count) joints")") { game in
            for target in targets { try game.removeJoint(target, from: mode.skeleton) }
        }
        if let updated = game.skeletons[mode.skeleton] {
            pruneEditSelection(&mode, to: updated)
            if mode.active == nil, let fallback = updated.joints.first?.name {
                mode.joints = [fallback]
                mode.active = fallback
            }
            boneEdit = mode
        }
    }

    /// Rename a joint and atomically rewrite every pose stack, clip, attachment
    /// and ragdoll referencing it.
    func renameEditJoint(_ name: String, to proposed: String, rewriteReferences: Bool = true) {
        guard var mode = boneEditing else { return }
        let new = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty, new != name else { return }
        edit("Rename joint \(name)") { game in
            try game.renameJoint(name, to: new, in: mode.skeleton, rewriteReferences: rewriteReferences)
        }
        if game.skeletons[mode.skeleton]?.index(of: new) != nil {
            if mode.joints.remove(name) != nil { mode.joints.insert(new) }
            if mode.active == name { mode.active = new }
            if mode.hover == name { mode.hover = new }
            boneEdit = mode
        }
    }

    /// Mirror all sided chains from one side of `axis` to the other.
    func symmetrizeEditSkeleton(axis: Int = 0, side: Int = 1) {
        guard let mode = boneEditing else { return }
        edit("Symmetrize skeleton") { game in
            try game.editSkeleton(mode.skeleton) { _ = try $0.symmetrize(axis: axis, side: side) }
        }
    }

    /// Set or clear a joint's explicit tail offset in its local axes.
    func setEditJointTail(_ name: String, to tail: V3?) {
        guard let mode = boneEditing else { return }
        edit("Set joint tail") { game in
            try game.editSkeleton(mode.skeleton) { skeleton in
                guard let i = skeleton.index(of: name) else {
                    try skeleton.move(name)
                    return
                }
                skeleton.joints[i].tail = tail
                skeleton = try skeleton.validated()
            }
        }
    }
}
#endif
