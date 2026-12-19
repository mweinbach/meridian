#if os(macOS)
import Foundation
import Meridian

enum SelectMode {
    /// Replace the set. Shift extends in the Blender manner: add, make active, or drop the active
    /// element. Command toggles membership without changing the active element unless needed.
    case replace, extend, toggle

    init(shift: Bool, command: Bool) { self = command ? .toggle : shift ? .extend : .replace }
}

extension Selection {
    /// Entities by name, then lights by index.
    static func order(_ a: Selection, _ b: Selection) -> Bool {
        switch (a, b) {
        case (.entity(let x), .entity(let y)): x < y
        case (.light(let x), .light(let y)): x < y
        case (.entity, _), (.world, .light): true
        default: false
        }
    }

    var entityID: String? { if case .entity(let id) = self { id } else { nil } }
}

extension Editor {
    func exists(_ target: Selection) -> Bool {
        switch target {
        case .world: true
        case .entity(let id): game.entities[id] != nil
        case .light(let index): game.environment.lights.indices.contains(index)
        }
    }

    var selectedIDs: [String] { picked.compactMap(\.entityID).sorted() }
    var selectedLights: [Int] { picked.compactMap { if case .light(let i) = $0 { i } else { nil } }.sorted() }
    var selectionCount: Int { picked.count }

    /// Selected entities with no selected ancestor. Transforming only these moves
    /// every selected descendant exactly once.
    var topLevelIDs: [String] {
        let ids = Set(selectedIDs)
        return ids.filter { id in
            var parent = game.entities[id]?.parent, guardCount = 0
            while let key = parent, guardCount < 64 {
                if ids.contains(key) { return false }
                parent = game.entities[key]?.parent
                guardCount += 1
            }
            return true
        }.sorted()
    }

    /// Hidden objects and anything below a hidden or locked ancestor stay out of viewport picks.
    func pickable(_ id: String) -> Bool {
        if isHiddenInViewportByCollection(id) { return false }
        var key: String? = id, count = 0
        while let current = key, let item = game.entities[current], count < 64 {
            if item.hidden == true || locked.contains(current) || game.isLockedByCollection(current) { return false }
            key = item.parent
            count += 1
        }
        return key == nil
    }

    func isLocked(_ id: String) -> Bool {
        var key: String? = id, count = 0
        while let current = key, count < 64 {
            if locked.contains(current) || game.isLockedByCollection(current) { return true }
            key = game.entities[current]?.parent
            count += 1
        }
        return false
    }

    func isSelected(_ target: Selection) -> Bool { picked.contains(target) }

    func select(_ target: Selection, mode: SelectMode) {
        guard mode != .replace, target != .world else { choose(target); return }
        var next = picked
        var active = selection
        switch mode {
        case .replace: break
        case .extend:
            if !next.contains(target) || active != target { next.insert(target); active = target }
            else { next.remove(target); active = next.sorted(by: Selection.order).first ?? .world }
        case .toggle:
            if next.remove(target) == nil { next.insert(target); if active == .world { active = target } }
            else if active == target { active = next.sorted(by: Selection.order).first ?? .world }
        }
        setSelection(next, active: active)
    }

    /// Replace the set wholesale. The active element is kept when it remains a member.
    func setSelection(_ items: Set<Selection>, active: Selection? = nil) {
        let valid = items.filter { $0 != .world && exists($0) }
        let lead = active.flatMap { valid.contains($0) ? $0 : nil }
            ?? (valid.contains(selection) ? selection : valid.sorted(by: Selection.order).first) ?? .world
        let keep = tool
        choose(lead)
        picked = valid
        if valid.contains(where: { $0.entityID != nil }) && keep != .sculpt { tool = keep }
        if valid.count > 1, tool == .scale, valid.contains(where: { $0.entityID.flatMap { game.entities[$0]?.isFluid } == true }) {
            tool = .move
        }
    }

    private var everything: Set<Selection> {
        Set(game.entities.keys.filter(pickable).map(Selection.entity))
            .union(game.environment.lights.indices.map(Selection.light))
    }

    func selectAll() { setSelection(everything) }
    func selectNone() { choose(.world) }
    func invertSelection() { setSelection(everything.subtracting(picked)) }

    private func children(of ids: Set<String>, recursive: Bool) -> Set<String> {
        var result = Set<String>(), frontier = ids
        while !frontier.isEmpty {
            let next = Set(game.entities.values.filter { $0.parent.map(frontier.contains) == true }.map(\.id))
            frontier = next.subtracting(result)
            result.formUnion(frontier)
            if !recursive { break }
        }
        return result
    }

    /// Direct children of the selection, which keeps its active element.
    func selectChildren(extend: Bool = false) {
        let found = children(of: Set(selectedIDs), recursive: false).map(Selection.entity)
        guard !found.isEmpty else { return }
        setSelection(extend ? picked.union(found) : Set(found))
    }

    /// The selected objects and all of their descendants.
    func selectHierarchy() {
        let ids = Set(selectedIDs)
        setSelection(picked.union(children(of: ids, recursive: true).map(Selection.entity)))
    }

    /// Outliner shift-click: every row between the active row and `target`, inclusive.
    func selectRange(to target: Selection, in rows: [Selection], extend: Bool) {
        guard let end = rows.firstIndex(of: target) else { return }
        let start = rows.firstIndex(of: selection) ?? end
        let span = Set(rows[min(start, end)...max(start, end)])
        setSelection(extend ? picked.union(span) : span, active: target)
    }

    func toggleLock(_ id: String) {
        if locked.remove(id) == nil {
            locked.insert(id)
            transform = nil
        }
    }

    /// Light indices shift when one is removed. Keep the set pointing at the same fixtures.
    func remapLights(removing removed: [Int]) {
        let gone = Set(removed)
        func shift(_ target: Selection) -> Selection? {
            guard case .light(let index) = target else { return target }
            if gone.contains(index) { return nil }
            return .light(index - removed.filter { $0 < index }.count)
        }
        let active = shift(selection)
        setSelection(Set(picked.compactMap(shift)), active: active)
    }
}
#endif
