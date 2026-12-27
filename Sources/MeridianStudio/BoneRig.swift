#if os(macOS)
import Foundation
import Meridian

/// A rig as presented: every named joint with its world frame and a drawn
/// bone from its origin towards its main child. Drawing, picking, selection
/// walks and posing all read this one snapshot.
struct BoneRig {
    struct Bone {
        let info: JointInfo
        var children: [String] = []
        let head: D3
        var tail: D3
        let frame: Mat3
        var name: String { info.name }
        var parent: String? { info.parent }
        var length: Double { ((tail - head) * (tail - head)).sum().squareRoot() }
    }

    private(set) var bones: [Bone] = []
    private(set) var index: [String: Int] = [:]
    var groups: CharacterRig?

    init(_ joints: [JointInfo]) {
        for info in joints {
            index[info.name] = bones.count
            let head = BoneMath.point(info.world.translation)
            bones.append(Bone(info: info, head: head, tail: head, frame: BoneMath.world(info)))
        }
        for i in bones.indices { if let p = bones[i].parent, let j = index[p] { bones[j].children.append(bones[i].name) } }
        // The tail meets the child lying most along the bone's own +Y, glTF's bone axis.
        for i in bones.indices {
            let up = bones[i].frame.y
            let best = bones[i].children.compactMap { self[$0] }.filter { $0.head != bones[i].head }.max { a, b in
                (BoneMath.unit(a.head - bones[i].head) * up).sum() < (BoneMath.unit(b.head - bones[i].head) * up).sum()
            }
            if let best { bones[i].tail = best.head }
        }
        for i in bones.indices where bones[i].tail == bones[i].head {
            let reach = bones[i].parent.flatMap { self[$0] }.map { $0.length * 0.6 } ?? 0
            bones[i].tail = bones[i].head + bones[i].frame.y * max(0.02, reach)
        }
    }

    subscript(_ name: String) -> Bone? { index[name].map { bones[$0] } }
    var names: [String] { bones.map(\.name) }

    /// Named ancestors from the root down.
    func ancestors(of name: String) -> [String] {
        var result = [String](), key = self[name]?.parent
        while let current = key, result.count < bones.count { result.insert(current, at: 0); key = self[current]?.parent }
        return result
    }

    func descendants(of name: String) -> [String] {
        var result = [String](), stack = self[name]?.children.reversed().map { $0 } ?? []
        while let next = stack.popLast() {
            result.append(next)
            stack += (self[next]?.children ?? []).reversed()
        }
        return result
    }

    /// The tip and up to `length - 1` named ancestors, root first.
    func chain(to tip: String, length: Int) -> [String] {
        guard self[tip] != nil else { return [] }
        return Array(ancestors(of: tip).suffix(max(0, length - 1))) + [tip]
    }

    /// The bone whose drawn segment passes closest to a pixel, within `slop`.
    /// Ties go to the deeper bone so a hand wins over the forearm it touches.
    func hit(_ p: V2, slop: Float = 7, project: (D3) -> V2?) -> String? {
        var best: (name: String, distance: Float)?
        for bone in bones where groups?.group(containing: bone.name)?.canPick != false {
            guard let a = project(bone.head), let b = project(bone.tail) else { continue }
            let d = Self.distance(p, a, b)
            if d <= slop, best.map({ d <= $0.distance + 0.5 }) ?? true { best = (bone.name, d) }
        }
        return best?.name
    }

    /// Bones whose origin projects inside a rectangle.
    func inside(_ a: V2, _ b: V2, project: (D3) -> V2?) -> [String] {
        let low = pointwiseMin(a, b), high = pointwiseMax(a, b)
        return bones.compactMap { bone in
            guard groups?.group(containing: bone.name)?.canPick != false else { return nil }
            guard let q = project(bone.head), q.x >= low.x, q.x <= high.x, q.y >= low.y, q.y <= high.y else { return nil }
            return bone.name
        }
    }

    static func distance(_ p: V2, _ a: V2, _ b: V2) -> Float {
        let ab = b - a, ap = p - a
        let t = max(0, min(1, (ap.x * ab.x + ap.y * ab.y) / max(1e-6, ab.x * ab.x + ab.y * ab.y)))
        let d = ap - ab * t
        return (d.x * d.x + d.y * d.y).squareRoot()
    }

    /// Corners of the drawn octahedron: head, four waist points at a tenth of the length, tail.
    func octahedron(_ bone: Bone) -> [D3] {
        let axis = BoneMath.unit(bone.tail - bone.head), length = bone.length
        let side = BoneMath.unit(abs(axis.y) < 0.9 ? cross(axis, D3(0, 1, 0)) : cross(axis, D3(1, 0, 0)))
        let other = cross(axis, side), waist = bone.head + axis * (length * 0.18), r = length * 0.09
        return [bone.head, waist + side * r, waist + other * r, waist - side * r, waist - other * r, bone.tail]
    }

    private func cross(_ a: D3, _ b: D3) -> D3 { D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) }
}
#endif
