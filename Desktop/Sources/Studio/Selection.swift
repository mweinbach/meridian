import Foundation
import Meridian

enum GroupOperation: Equatable {
    case move(Int), yaw, scale, key

    var title: String {
        switch self {
        case .move(let axis): return "Move " + ["X", "Y", "Z"][axis] + " in world meters"
        case .yaw: return "Turn about world Y in degrees"
        case .scale: return "Uniform scale factor"
        case .key: return "Key group transforms"
        }
    }
}

extension StudioDocument {
    /// Only roots get a new local transform. Selected children already inherit
    /// the move. Read every frame before writing to avoid order-dependent keys.
    func transform(_ operation: GroupOperation, by amount: Double) throws {
        guard members.count > 1, amount.isFinite else { throw StudioIssue("Select a group and enter a finite value.") }
        let ids = Set(members)
        var roots = [(local: Entity, world: Entity, parent: Entity?)]()
        for id in members {
            try checkUnlocked(id)
            guard let item = game.entities[id] else { throw StudioIssue("Missing object \(id).") }
            var ancestor = item.parent
            while let key = ancestor, !ids.contains(key) { ancestor = game.entities[key]?.parent }
            if ancestor != nil { continue }
            let parent = item.parent.flatMap { displayed.presentedEntity($0) }
            guard item.joint == nil, item.parent == nil || parent != nil,
                  let world = displayed.presentedEntity(id) else {
                throw StudioIssue("Cannot group-transform \(id) in its current attachment.")
            }
            roots.append((shot?.staging(item, at: Double(tick)) ?? item, world, parent))
        }
        guard !roots.isEmpty else { throw StudioIssue("No editable roots.") }
        let pivot = roots.reduce(D3.zero) { $0 + $1.world.position } / Double(roots.count)
        var shift = D3.zero, turn = Quaternion.identity, factor = 1.0
        switch operation {
        case .key:
            guard shot != nil else { throw StudioIssue("Choose a take first.") }
            var keys = [(Entity, String, [Double])]()
            for root in roots {
                for path in ["position", "rotation", "scale"] {
                    guard let values = AnimationRegistry.value(path, of: root.local) else {
                        throw StudioIssue("Cannot key \(path) on \(root.local.id).")
                    }
                    keys.append((root.local, path, values))
                }
            }
            return try apply(keys)
        case .move(let axis): shift[axis] = amount
        case .yaw: turn = Quaternion(pitch: 0, yaw: amount * (.pi / 180), roll: 0)
        case .scale:
            guard amount > 0 else { throw StudioIssue("Use a positive scale factor.") }
            factor = amount
        }
        var changes = [(Entity, String, [Double])]()
        for (local, world, parent) in roots {
            let frame = parent?.rotation ?? .identity
            let scale = parent.map { D3($0.scale) } ?? D3(repeating: 1)
            let offset = world.position - pivot
            let delta = shift + turn.rotate(offset * factor) - offset
            let point = local.position + frame.conjugate.rotate(delta) / scale
            changes.append((local, "position", [point.x, point.y, point.z]))
            switch operation {
            case .move, .key: break
            case .yaw:
                let angles = (frame.conjugate * turn * frame * local.rotation).euler
                changes.append((local, "rotation", [angles.yaw, angles.pitch, angles.roll]))
            case .scale:
                changes.append((local, "scale", (0..<3).map { Double(local.scale[$0]) * factor }))
            }
        }
        try apply(changes)
    }
}
