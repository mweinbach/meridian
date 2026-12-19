#if os(macOS)
import Foundation
import Meridian

/// Active transform gesture in bone edit mode.
enum BoneEditTransformKind: String, Equatable {
    case move = "Move"
    case extrude = "Extrude"
    case roll = "Roll"
}

/// What the pointer is doing in bone edit mode between down and up.
enum BoneEditPress: Equatable {
    case marquee(start: V2, end: V2)
    /// Pressed on a joint/bone; dragging past a few pixels starts moving it.
    case joint(String, start: V2)
}

/// In-flight modal move, extrude or roll gesture in bone edit mode.
/// Computes every update from the starting skeleton snapshot so repeated
/// pointer moves never drift.
struct BoneEditSession: Equatable {
    let kind: BoneEditTransformKind
    var constraint: Constraint = .free
    /// Model-space joint head positions when the gesture started.
    let startHeads: [String: V3]
    /// Model-space joint head positions of mirrored `.L`/`.R` twins moved alongside.
    let mirrorHeads: [String: String]
    let mirrorStartHeads: [String: V3]
    /// Local rest rotations when a roll gesture started.
    let startRotations: [String: Quaternion]
    /// Model-space local +Y bone axes when a roll gesture started.
    let startAxes: [String: D3]
    /// Active joint's world head at gesture start.
    let pivot: D3
    /// Entity's world orientation and scale at gesture start.
    let entityPose: Pose
    let active: String
    let anchor: V2
    var pointer: V2
    var dragging: Bool
    var childrenFollow: Bool
    var typed = ""

    /// Blender's lock grammar: X, Y or Z locks an axis; Shift locks the other two;
    /// pressing the same lock again frees it.
    mutating func key(_ text: String, shift: Bool) -> ModalOutcome {
        switch text.lowercased() {
        case "\u{1b}": return .cancel
        case "\r", "\u{3}", " ": return .confirm
        case "x", "y", "z":
            guard kind != .roll else { return .handled }
            let axis = ["x", "y", "z"].firstIndex(of: text.lowercased())!
            let lock: Constraint = shift ? .plane(axis) : .axis(axis)
            constraint = constraint == lock ? .free : lock
            return .handled
        case "\u{7f}", "\u{8}":
            guard !typed.isEmpty else { return .ignored }
            typed.removeLast()
            return .handled
        case "-":
            typed = typed.hasPrefix("-") ? String(typed.dropFirst()) : "-" + typed
            return .handled
        case let digit where digit.count == 1 && ((digit.first!.isASCII && digit.first!.isNumber) || digit == "."):
            if digit == ".", typed.contains(".") { return .handled }
            typed += digit
            return .handled
        default: return .ignored
        }
    }

    var typedValue: Double? { typed.isEmpty || typed == "-" || typed == "." ? nil : Double(typed) }

    /// Model-space translation delta for move/extrude at the current pointer or typed value.
    func modelDelta(view: ViewRays) -> V3 {
        let frame = entityPose.rotation
        var worldDelta = view.offset(from: anchor, to: pointer, pivot: pivot, constraint: constraint, frame: frame)
        if let value = typedValue {
            let axisIndex: Int = if case .axis(let i) = constraint { i } else { 0 }
            worldDelta = frame[axisIndex] * value
        }
        let sx = abs(entityPose.scale.x) > 1e-12 ? entityPose.scale.x : 1
        let sy = abs(entityPose.scale.y) > 1e-12 ? entityPose.scale.y : 1
        let sz = abs(entityPose.scale.z) > 1e-12 ? entityPose.scale.z : 1
        let localD = frame.transposed(worldDelta)
        return V3(Float(localD.x / sx), Float(localD.y / sy), Float(localD.z / sz))
    }

    /// Roll delta in radians for a roll gesture.
    func rollAngle(view: ViewRays) -> Double {
        if let degrees = typedValue { return degrees * .pi / 180 }
        let center = view.project(pivot) ?? view.size * 0.5
        let localAxis = startAxes[active] ?? D3(0, 1, 0)
        let worldAxis = BoneMath.unit(entityPose.rotation(localAxis))
        return view.angle(from: anchor, to: pointer, around: center, axis: worldAxis)
    }

    func summary(view: ViewRays) -> String {
        let label = startHeads.count == 1 ? PoseLane.short(active) : "\(startHeads.count) joints"
        let entry = typed.isEmpty ? "" : "  ·  [\(typed)]"
        switch kind {
        case .roll:
            let degrees = rollAngle(view: view) * 180 / .pi
            return String(format: "Roll %@  ·  %+.1f°%@", label, degrees, entry)
        case .move, .extrude:
            let lock = constraint == .free ? "" : "  ·  \(constraint.label)"
            let d = modelDelta(view: view)
            let amount = typedValue.map { String(format: "%.3f m", $0) }
                ?? String(format: "Δ %.3f  %.3f  %.3f m", d.x, d.y, d.z)
            return "\(kind.rawValue) \(label)\(lock)  ·  \(amount)\(entry)"
        }
    }
}

/// Snapshot of an authored skeleton's rest pose in world space, used for
/// drawing octahedral bones, joint spheres, local-axis triads, and picking.
struct BoneEditRig {
    struct Node {
        let joint: SkeletonJoint
        let index: Int
        var children: [String] = []
        let head: D3
        var tail: D3
        /// True when `tail` ends at an explicit or synthetic leaf tip rather than a child head.
        var isLeaf: Bool = false
        /// Orthonormal world-space local axes (X, Y, Z) of the joint at rest.
        let frame: Mat3
        var name: String { joint.name }
        var parent: String? { joint.parent }
        var length: Double { ((tail - head) * (tail - head)).sum().squareRoot() }
    }

    let nodes: [Node]
    let index: [String: Int]
    let pose: Pose

    init(skeleton: Skeleton, pose: Pose) {
        self.pose = pose
        let frames = skeleton.restFrames
        var list: [Node] = []
        var map: [String: Int] = [:]
        list.reserveCapacity(skeleton.joints.count)
        for (i, joint) in skeleton.joints.enumerated() {
            map[joint.name] = i
            let rf = frames.indices.contains(i) ? frames[i] : Skeleton.RestFrame(position: joint.position, x: V3(1, 0, 0), y: V3(0, 1, 0), z: V3(0, 0, 1))
            let head = pose.position + pose.rotation(D3(rf.position) * pose.scale)
            let wx = BoneMath.unit(pose.rotation(D3(rf.x)))
            let wy = BoneMath.unit(pose.rotation(D3(rf.y)))
            let wz = BoneMath.unit(pose.rotation(D3(rf.z)))
            list.append(Node(joint: joint, index: i, head: head, tail: head, frame: Mat3(x: wx, y: wy, z: wz)))
        }
        for i in list.indices {
            if let p = list[i].parent, let pi = map[p] { list[pi].children.append(list[i].name) }
        }
        for i in list.indices {
            let head = list[i].head
            let up = list[i].frame.y
            var bestChild: D3?
            var bestAlign = -Double.infinity
            for childName in list[i].children {
                guard let ci = map[childName] else { continue }
                let ch = list[ci].head
                let diff = ch - head
                let dist = (diff * diff).sum().squareRoot()
                guard dist > 1e-8 else { continue }
                let align = ((diff / dist) * up).sum()
                if align > bestAlign + 1e-6 {
                    bestAlign = align
                    bestChild = ch
                }
            }
            if let bestChild {
                list[i].tail = bestChild
                list[i].isLeaf = false
            } else if let explicitTail = list[i].joint.tail, length(explicitTail) > 1e-6 {
                let rf = frames[i]
                let localTip = rf.position + rf.x * explicitTail.x + rf.y * explicitTail.y + rf.z * explicitTail.z
                list[i].tail = pose.position + pose.rotation(D3(localTip) * pose.scale)
                list[i].isLeaf = true
            } else {
                let parentLen = list[i].parent.flatMap { map[$0] }.map { list[$0].length * 0.6 } ?? 0.25
                list[i].tail = head + up * max(0.05, parentLen)
                list[i].isLeaf = true
            }
        }
        self.nodes = list
        self.index = map
    }

    subscript(_ name: String) -> Node? { index[name].map { nodes[$0] } }
    var names: [String] { nodes.map(\.name) }

    /// Pick the joint sphere or bone segment closest to pixel `p`.
    /// Joint head spheres take slight precedence over bone bodies so dense
    /// hierarchies are easy to grab.
    func hit(_ p: V2, headSlop: Float = 10, boneSlop: Float = 7, project: (D3) -> V2?) -> String? {
        var bestHead: (name: String, dist: Float)?
        for node in nodes {
            guard let h = project(node.head) else { continue }
            let diff = p - h
            let d = (diff.x * diff.x + diff.y * diff.y).squareRoot()
            if d <= headSlop, bestHead.map({ d <= $0.dist + 0.25 }) ?? true {
                bestHead = (node.name, d)
            }
        }
        if let bestHead { return bestHead.name }
        var bestBone: (name: String, dist: Float)?
        for node in nodes {
            guard let a = project(node.head), let b = project(node.tail) else { continue }
            let d = BoneRig.distance(p, a, b)
            if d <= boneSlop, bestBone.map({ d <= $0.dist + 0.5 }) ?? true {
                bestBone = (node.name, d)
            }
        }
        return bestBone?.name
    }

    func inside(_ a: V2, _ b: V2, project: (D3) -> V2?) -> [String] {
        let low = pointwiseMin(a, b), high = pointwiseMax(a, b)
        return nodes.compactMap { node in
            guard let q = project(node.head), q.x >= low.x, q.x <= high.x, q.y >= low.y, q.y <= high.y else { return nil }
            return node.name
        }
    }

    /// Six octahedron vertices: head, four waist corners at 18% length, tail.
    func octahedron(_ node: Node) -> [D3] {
        let axis = BoneMath.unit(node.tail - node.head)
        let len = node.length
        let ref = abs(axis.y) < 0.9 ? D3(0, 1, 0) : D3(1, 0, 0)
        let side = BoneMath.unit(Self.cross(axis, ref))
        let other = Self.cross(axis, side)
        let waist = node.head + axis * (len * 0.18)
        let r = len * 0.095
        return [node.head, waist + side * r, waist + other * r, waist - side * r, waist - other * r, node.tail]
    }

    private static func cross(_ a: D3, _ b: D3) -> D3 {
        D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
    }
}

/// Session state for interactive rest-pose skeleton editing in Studio.
struct BoneEditMode: Equatable {
    var entity: String
    var binding: String
    var skeleton: String
    var joints = Set<String>()
    var active: String?
    var hover: String?
    var mirror = false
    var childrenFollow = false
    var showAxes = true
    var showNames = false
    var inFront = true
    var session: BoneEditSession?
    var press: BoneEditPress?
}

extension Editor {
    /// True when the selected entity draws a binding backed by an editable skeleton.
    var canEditBones: Bool { !playing && selectedBinding != nil }

    /// Active bone edit mode, or nil once its object/skeleton is gone, another mode took over or Play began.
    var boneEditing: BoneEditMode? {
        guard let mode = boneEdit, !playing, poseMode == nil, meshEdit == nil, weightPaint == nil,
              sculptMode == nil, paintMode == nil, groomMode == nil, curveEdit == nil,
              game.entities[mode.entity]?.mesh == mode.binding,
              game.bindings[mode.binding]?.skeleton == mode.skeleton,
              game.skeletons[mode.skeleton] != nil else { return nil }
        return mode
    }

    func boneEditSkeleton() -> Skeleton? {
        boneEditing.flatMap { game.skeletons[$0.skeleton] }
    }

    func boneEditModelPose() -> Pose {
        guard let mode = boneEditing,
              let item = presented.game.worldEntity(mode.entity) ?? game.worldEntity(mode.entity) else {
            return Pose(position: .zero, rotation: .identity, scale: D3(repeating: 1))
        }
        return Pose(item)
    }

    func boneEditRig() -> BoneEditRig? {
        guard let skeleton = boneEditSkeleton() else { return nil }
        return BoneEditRig(skeleton: skeleton, pose: boneEditModelPose())
    }

    func enterBoneEdit() {
        guard !playing, let item = entity, let bindingKey = selectedBinding,
              let binding = game.bindings[bindingKey],
              let skeleton = game.skeletons[binding.skeleton] else { return }
        focusViewport()
        finishGesture()
        leaveMeshEdit()
        if poseMode != nil { exitPoseMode() }
        if weightPaint != nil { leaveWeightPaint() }
        if sculptMode != nil { leaveSculptMode() }
        if paintMode != nil { leavePaintMode() }
        if groomMode != nil { leaveGroomMode() }
        if curveEdit != nil { leaveCurveEdit() }
        if tool == .sculpt { tool = .move }
        let first = skeleton.joints.first?.name
        boneEdit = BoneEditMode(entity: item.id, binding: bindingKey, skeleton: binding.skeleton,
                                joints: first.map { [$0] } ?? [], active: first)
    }

    func leaveBoneEdit() {
        cancelBoneEditSession()
        guard boneEdit != nil else { return }
        boneEdit = nil
        focusViewport()
    }

    func toggleBoneEdit() {
        if boneEditing != nil { leaveBoneEdit() } else { enterBoneEdit() }
    }
}
#endif
