#if os(macOS)
import Foundation
import Meridian

enum AlignEdge: String, CaseIterable { case low = "Min", center = "Center", high = "Max", active = "Active" }

extension Editor {
    static let groupLocator = "Group locator"

    /// Apply one change to every selected object as a single undo step.
    func modifyAll(_ label: String? = nil, _ change: (inout Entity) -> Void) {
        let ids = selectedIDs
        guard ids.count > 1 else { modify(change); return }
        var changed = [Entity]()
        for id in ids {
            guard var item = game.entities[id] else { continue }
            let original = item
            change(&item)
            if item != original { changed.append(item) }
        }
        guard !changed.isEmpty else { return }
        edit(label ?? "Edit \(ids.count) objects") { game in for item in changed { try game.upsert(item) } }
    }

    /// The value every selected object shares, or nil for a mixed field.
    func shared<T: Equatable>(_ value: (Entity) -> T) -> T? {
        let values = selectedIDs.compactMap { game.entities[$0] }.map(value)
        guard let first = values.first, values.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    /// H hides the selected objects; Option-H reveals every hidden object. One undo step each.
    func setHidden(_ hide: Bool) {
        let targets = hide ? selectedIDs : game.entities.values.filter { $0.hidden == true }.map(\.id).sorted()
        guard !targets.isEmpty else { return }
        edit(hide ? "Hide \(targets.count == 1 ? targets[0] : "\(targets.count) objects")" : "Reveal hidden objects") { game in
            for id in targets {
                guard var item = game.entities[id] else { continue }
                item.hidden = hide ? true : nil
                try game.upsert(item)
            }
            if hide { choose(.world) }
        }
    }

    func duplicateSelection() {
        let ids = topLevelIDs, lights = selectedLights
        guard !(ids.isEmpty && lights.isEmpty) else { return }
        let shift = D3(game.camera.right) * 1.5
        edit(ids.count + lights.count == 1 ? "Duplicate \(ids.first ?? "light")" : "Duplicate \(ids.count + lights.count) objects") { game in
            var copies = Set<Selection>(), active: Selection?
            for id in ids {
                let copy = name(id)
                try game.clone(id, as: copy, offset: shift)
                copies.insert(.entity(copy))
                if selection == .entity(id) { active = .entity(copy) }
            }
            for index in lights {
                var point = game.environment.lights[index]
                point.position += D3(game.camera.right)
                game.environment.lights.append(point)
                let copy = Selection.light(game.environment.lights.count - 1)
                copies.insert(copy)
                if selection == .light(index) { active = copy }
            }
            setSelection(copies, active: active)
        }
    }

    func deleteSelection() {
        let ids = topLevelIDs, lights = selectedLights
        guard !(ids.isEmpty && lights.isEmpty) else { return }
        edit(ids.count + lights.count == 1 ? "Delete \(ids.first ?? "light")" : "Delete \(ids.count + lights.count) objects") { game in
            for id in ids {
                guard game.remove(id) else {
                    throw StudioError.message("A mission, trigger, joint or cutscene uses “\(id)” or one of its children. Update those references before deleting it.")
                }
            }
            for index in lights.sorted(by: >) { game.environment.lights.remove(at: index) }
            choose(.world)
        }
    }

    /// Parent the selection to a new invisible node at the pivot, keeping world transforms.
    func groupSelection() {
        let ids = movableIDs
        guard !ids.isEmpty, let center = transformPivot else { return }
        let parents = Set(ids.map { game.entities[$0]?.parent })
        let group = name("Group")
        edit("Group \(ids.count) objects") { game in
            if game.mesh(Self.groupLocator) == nil {
                try game.modelShape(ShapeRecipe(kind: "box", radius: 0.0001, height: 0.0002), as: Self.groupLocator)
            }
            try game.upsert(Entity(id: group, mesh: Self.groupLocator, position: center))
            if parents.count == 1, let shared = parents.first ?? nil { try game.reparent(group, to: shared) }
            for id in ids { try game.reparent(id, to: group) }
            collapsed.remove(group)
            setSelection(Set(ids.map(Selection.entity)).union([.entity(group)]), active: .entity(group))
        }
    }

    /// Detach selected objects from their parents without moving them.
    func unparentSelection() {
        let ids = selectedIDs.filter { game.entities[$0]?.parent != nil && !isLocked($0) }
        guard !ids.isEmpty else { return }
        edit(ids.count == 1 ? "Unparent \(ids[0])" : "Unparent \(ids.count) objects") { game in
            for id in ids { try game.reparent(id, to: nil) }
        }
    }

    private func placeWorld(_ updates: [String: D3], lights: [Int: D3], label: String) {
        edit(label) { game in
            for (id, point) in updates.sorted(by: { $0.key < $1.key }) {
                guard var item = game.entities[id], var world = Pose.world(id, in: game.entities) else { continue }
                world.position = point
                let local = item.parent.flatMap { Pose.world($0, in: game.entities) }?.local(world) ?? world
                item.position = local.position
                try game.upsert(item)
            }
            for (index, point) in lights { game.environment.lights[index].position = point }
        }
    }

    private var alignable: (ids: [String: D3], lights: [Int: D3]) {
        var ids = [String: D3]()
        for id in movableIDs { if let pose = Pose.world(id, in: game.entities) { ids[id] = pose.position } }
        var lights = [Int: D3]()
        for i in selectedLights where game.environment.lights.indices.contains(i) { lights[i] = game.environment.lights[i].position }
        return (ids, lights)
    }

    /// Line every selected origin up on one world axis.
    func align(axis: Int, to edge: AlignEdge) {
        var (ids, lights) = alignable
        let values = Array(ids.values) + Array(lights.values)
        guard values.count > 1 else { return }
        let low = values.map { $0[axis] }.min()!, high = values.map { $0[axis] }.max()!
        let target: Double
        switch edge {
        case .low: target = low
        case .high: target = high
        case .center: target = (low + high) / 2
        case .active:
            if case .entity(let id) = selection, let p = ids[id] { target = p[axis] }
            else if case .light(let i) = selection, let p = lights[i] { target = p[axis] }
            else { return }
        }
        for key in ids.keys { ids[key]![axis] = target }
        for key in lights.keys { lights[key]![axis] = target }
        placeWorld(ids, lights: lights, label: "Align \(values.count) objects")
    }

    /// Space selected origins evenly between the outermost two along one world axis.
    func distribute(axis: Int) {
        var (ids, lights) = alignable
        let order = ids.map { (Selection.entity($0.key), $0.value) } + lights.map { (Selection.light($0.key), $0.value) }
        guard order.count > 2 else { return }
        let sorted = order.sorted { $0.1[axis] == $1.1[axis] ? Selection.order($0.0, $1.0) : $0.1[axis] < $1.1[axis] }
        let low = sorted.first!.1[axis], step = (sorted.last!.1[axis] - low) / Double(sorted.count - 1)
        for (i, entry) in sorted.enumerated() {
            let value = low + step * Double(i)
            switch entry.0 {
            case .entity(let id): ids[id]![axis] = value
            case .light(let index): lights[index]![axis] = value
            case .world: break
            }
        }
        placeWorld(ids, lights: lights, label: "Distribute \(order.count) objects")
    }
}
#endif
