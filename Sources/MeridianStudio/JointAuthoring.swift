#if os(macOS)
import Foundation
import Meridian

/// The rules behind the joint panel and the joint handles: what a new joint
/// looks like, how an axis changes motion, and how moving the anchor or
/// turning the axis rewrites the two frames.
enum JointAuthoring {
    static func title(_ kind: Joint.Kind) -> String {
        switch kind {
        case .ball: "Ball"
        case .hinge: "Hinge"
        case .slider: "Slider"
        case .fixed: "Weld"
        case .coneTwist: "Cone and twist"
        case .universal: "Universal"
        case .wheel: "Wheel"
        case .sixDOF: "Custom, axis by axis"
        }
    }

    static func axisTitle(_ name: String) -> String {
        switch name {
        case "x": "Slide along X"
        case "y": "Slide along Y"
        case "z": "Slide along Z"
        case "twist": "Twist about X"
        case "swingY": "Swing about Y"
        default: "Swing about Z"
        }
    }

    static func isAngular(_ name: String) -> Bool { Joint.angularNames.contains(name) }

    /// Shown in degrees for turning and in metres for sliding.
    static func shown(_ value: Double, angular: Bool) -> Double { angular ? value * 180 / .pi : value }
    static func stored(_ value: Double, angular: Bool) -> Double { angular ? value * .pi / 180 : value }

    /// What a joint can connect to: solids and bodies other than triggers and breakable walls.
    static func candidates(for id: String, in game: Game) -> [String] {
        game.entities.values.filter {
            $0.id != id && $0.fracture == nil && $0.body?.kind != .trigger && ($0.body != nil || $0.solid == true)
        }.map(\.id).sorted()
    }

    /// A name no joint or coupling uses yet.
    static func freeName(_ base: String, in game: Game) -> String {
        let used = Set(game.jointNames)
        var name = base, n = 1
        while used.contains(name) { n += 1; name = "\(base) \(n)" }
        return name
    }

    /// A joint between `a` and `b`, or the world, as they stand. The anchor is
    /// the midpoint of the two, or `a`'s origin; the axis is `a`'s own X.
    static func make(_ kind: Joint.Kind, a: String, b: String?, in game: Game) throws -> Joint {
        guard let first = game.worldEntity(a) else { throw JointError("No object named \(a)") }
        var anchor = first.position
        if let b, let second = game.worldEntity(b) { anchor = (first.position + second.position) * 0.5 }
        var joint = try game.joint(kind, a: a, b: b, anchor: anchor, axis: first.rotation.rotate(D3(1, 0, 0)))
        // All six free is no joint at all; start a custom one as a ball and let each axis be opened.
        if kind == .sixDOF { joint.linear = Array(repeating: Joint.Axis(.locked), count: 3) }
        return joint
    }

    /// An axis given a new motion, with what that motion cannot carry removed
    /// and a starting range when it becomes limited.
    static func setting(_ axis: Joint.Axis, to motion: Joint.Motion, angular: Bool) -> Joint.Axis {
        var next = axis
        next.motion = motion
        switch motion {
        case .locked:
            next = Joint.Axis(.locked)
        case .free:
            next.limit = nil
        case .limited:
            if next.limit == nil {
                next.limit = angular ? Joint.Limit(lower: -.pi / 4, upper: .pi / 4) : Joint.Limit(lower: -0.5, upper: 0.5)
            }
        }
        return next
    }

    /// World pose of a joint's frame on one side: B's, or the world's when B is absent.
    static func frame(_ joint: Joint, side b: Bool, in game: Game) -> (position: D3, rotation: Quaternion)? {
        let frame = b ? joint.frameB : joint.frameA
        guard let id = b ? joint.b : joint.a else { return (frame.position, frame.rotation) }
        guard let body = game.worldEntity(id) else { return nil }
        return (body.position + body.rotation.rotate(frame.position), body.rotation * frame.rotation)
    }

    /// The joint with its anchor at a new world point on both sides.
    static func movingAnchor(_ joint: Joint, to point: D3, in game: Game) -> Joint? {
        guard let first = game.worldEntity(joint.a) else { return nil }
        var next = joint
        next.frameA.position = first.rotation.conjugate.rotate(point - first.position)
        if let b = joint.b {
            guard let second = game.worldEntity(b) else { return nil }
            next.frameB.position = second.rotation.conjugate.rotate(point - second.position)
        } else { next.frameB.position = point }
        return next
    }

    /// The joint with its X turned to a new world direction on both sides,
    /// by the shortest turn, so its other axes keep their relation to it.
    static func turningAxis(_ joint: Joint, to direction: D3, in game: Game) -> Joint? {
        let length = (direction * direction).sum().squareRoot()
        guard length > 1e-9, let a = frame(joint, side: false, in: game), let b = frame(joint, side: true, in: game) else { return nil }
        let from = a.rotation.rotate(D3(1, 0, 0)), to = direction / length
        let turn = shortestTurn(from, to)
        var next = joint
        let first = game.worldEntity(joint.a)!.rotation
        next.frameA.rotation = (first.conjugate * turn * a.rotation).normalized ?? joint.frameA.rotation
        let second = joint.b.flatMap { game.worldEntity($0)?.rotation } ?? .identity
        next.frameB.rotation = (second.conjugate * turn * b.rotation).normalized ?? joint.frameB.rotation
        return next
    }

    /// The rotation that takes unit `u` to unit `v` by the smallest angle.
    static func shortestTurn(_ u: D3, _ v: D3) -> Quaternion {
        let c = max(-1, min(1, (u * v).sum()))
        var axis = crossD(u, v)
        if (axis * axis).sum() < 1e-18 {
            guard c < 0 else { return .identity }
            axis = abs(u.x) < 0.9 ? crossD(u, D3(1, 0, 0)) : crossD(u, D3(0, 1, 0))
        }
        return Quaternion(axis: axis / (axis * axis).sum().squareRoot(), angle: acos(c))
    }
}

extension Editor {
    /// Add a six-axis joint between the selected entity and `other`, or the
    /// world, as one undo step, and show its handles. Returns its name.
    @discardableResult func addBodyJoint(_ kind: Joint.Kind, a: String, b: String?) -> String? {
        var made: String?
        edit("Add joint") { game in
            let name = JointAuthoring.freeName("\(a) \(JointAuthoring.title(kind).lowercased())", in: game)
            try game.setBodyJoint(try JointAuthoring.make(kind, a: a, b: b, in: game), named: name)
            made = name
        }
        if let made { physicsTools.joint = made }
        return made
    }

    /// Change a joint. Repeated changes of the same joint in quick succession merge into one step.
    func changeBodyJoint(_ name: String, _ change: (inout Joint) -> Void) {
        guard var joint = game.bodyJoints[name] else { return }
        let before = joint
        change(&joint)
        guard joint != before else { return }
        edit("Edit joint", coalesce: "joint:\(name)") { try $0.setBodyJoint(joint, named: name) }
    }

    func removeBodyJoint(_ name: String) {
        edit("Remove joint") { try $0.setBodyJoint(nil, named: name) }
        if game.bodyJoints[name] == nil, physicsTools.joint == name { physicsTools.joint = nil }
    }

    /// Rename a joint and the couplings' references to it, as one step.
    func renameBodyJoint(_ name: String, to next: String) {
        let next = next.trimmingCharacters(in: .whitespaces)
        guard next != name, !next.isEmpty, let joint = game.bodyJoints[name] else { return }
        edit("Rename joint") { game in
            guard !game.jointNames.contains(next) else { throw JointError("A joint or coupling is already named \(next)") }
            let users = game.couplings.filter { $0.value.a == name || $0.value.b == name }
            for key in users.keys.sorted() { try game.setCoupling(nil, named: key) }
            try game.setBodyJoint(nil, named: name)
            try game.setBodyJoint(joint, named: next)
            for (key, coupling) in users.sorted(by: { $0.key < $1.key }) {
                var renamed = coupling
                if renamed.a == name { renamed.a = next }
                if renamed.b == name { renamed.b = next }
                try game.setCoupling(renamed, named: key)
            }
        }
        if game.bodyJoints[next] != nil, physicsTools.joint == name { physicsTools.joint = next }
    }

    func moveJointAnchor(_ name: String, to point: D3) {
        guard let joint = game.bodyJoints[name], let next = JointAuthoring.movingAnchor(joint, to: point, in: game) else { return }
        changeBodyJoint(name) { $0 = next }
    }

    func turnJointAxis(_ name: String, to direction: D3) {
        guard let joint = game.bodyJoints[name], let next = JointAuthoring.turningAxis(joint, to: direction, in: game) else { return }
        changeBodyJoint(name) { $0 = next }
    }
}
#endif
