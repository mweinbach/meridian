import Foundation

extension PolyMesh {
    /// A declarative selector that resolves to exactly `selection` on this
    /// mesh, in the form most likely to keep its meaning when earlier steps of
    /// a stack change. Tried in order: everything; sharp or open edges; faces
    /// by direction, part, shell or flat region; edge loops and rings; a box
    /// midway to the nearest unselected element; a few nearest-to-point picks;
    /// and, last, raw indices, which only survive edits that keep the element order.
    public func selector(for selection: PolySelection) -> PolySelector {
        let element = selection.element
        precondition(selection.mask.count == count(of: element), "The selection belongs to another mesh")
        guard !selection.isEmpty else { return PolySelector(kind: "index", element: element, indices: []) }
        if !selection.mask.contains(false) { return .all(element) }
        func exact(_ candidate: PolySelector?) -> PolySelector? {
            guard let candidate, (try? select(candidate)) == selection else { return nil }
            return candidate
        }
        func lowered(_ candidate: PolySelector?) -> PolySelector? {
            guard let candidate else { return nil }
            if candidate.element == nil, ["normal", "part", "sharp", "boundary", "coplanar", "loop", "ring", "linked", "union"]
                .contains(candidate.kind) {
                var copy = candidate
                copy.element = element
                return copy
            }
            return PolySelector(kind: "union", element: element, of: [candidate])
        }
        if element == .edge, let found = exact(fitFlags(selection)) { return found }
        let faces = converting(selection, to: .face)
        if !faces.isEmpty, element == .face || converting(faces, to: element) == selection {
            let fitted = fitFaces(faces)
            if let found = exact(element == .face ? fitted : lowered(fitted)) { return found }
        }
        let edges = converting(selection, to: .edge)
        if element != .face, !edges.isEmpty, element == .edge || converting(edges, to: .vertex) == selection {
            let fitted = fitChains(edges)
            if let found = exact(element == .edge ? fitted : lowered(fitted)) { return found }
        }
        if selection.count > 4, let found = exact(fitBox(selection)) { return found }
        if let found = exact(fitNearest(selection)) { return found }
        if let found = exact(fitBox(selection)) { return found }
        return PolySelector(kind: "index", element: element, indices: selection.indices)
    }

    /// One `nearest` pick per element, while resolving them stays cheap.
    private func seeds(_ element: PolyElement, _ indices: [Int], limit: Int = 32) -> PolySelector? {
        guard !indices.isEmpty, indices.count <= limit, indices.count * count(of: element) <= 1_000_000 else { return nil }
        let picks = indices.map { PolySelector.nearest(element, to: position(of: element, $0)) }
        return picks.count == 1 ? picks[0] : PolySelector(kind: "union", of: picks)
    }

    private func fitNearest(_ selection: PolySelection) -> PolySelector? { seeds(selection.element, selection.indices) }

    /// The first selected element of each group that `close` grows from one element.
    private func representatives(_ selection: PolySelection, close: (PolySelection) -> PolySelection) -> [Int]? {
        guard close(selection) == selection else { return nil }
        var covered = [Bool](repeating: false, count: selection.mask.count), found: [Int] = []
        for i in selection.indices where !covered[i] {
            var one = [Bool](repeating: false, count: selection.mask.count)
            one[i] = true
            for j in close(PolySelection(selection.element, one)).indices { covered[j] = true }
            found.append(i)
            if found.count > 32 { return nil }
        }
        return found
    }

    private func fitFaces(_ faces: PolySelection) -> PolySelector? {
        func matches(_ candidate: PolySelector) -> Bool { (try? select(candidate)) == faces }
        // Directions: a box side, a cap, every face of a flat plane.
        var directions: [V3] = []
        for f in faces.indices {
            let n = faceNormal(f)
            if !directions.contains(where: { dot($0, n) > 0.99985 }) { directions.append(n) }
            if directions.count > 8 { break }
        }
        if directions.count <= 8, !directions.contains(.zero) {
            let picks = directions.map { PolySelector.faces(facing: $0) }
            let candidate = picks.count == 1 ? picks[0] : PolySelector(kind: "union", of: picks)
            if matches(candidate) { return candidate }
        }
        let chosen = Set(faces.indices.map { parts[$0] }).sorted()
        if chosen.count <= 8 {
            let picks = chosen.map { PolySelector(kind: "part", part: $0) }
            let candidate = picks.count == 1 ? picks[0] : PolySelector(kind: "union", of: picks)
            if matches(candidate) { return candidate }
        }
        if let shells = representatives(faces, close: linked), let seed = seeds(.face, shells) {
            return PolySelector(kind: "linked", of: [seed])
        }
        if let regions = representatives(faces, close: { coplanar($0, angle: 0.0175) }), let seed = seeds(.face, regions) {
            return PolySelector(kind: "coplanar", of: [seed])
        }
        return nil
    }

    private func fitFlags(_ edges: PolySelection) -> PolySelector? {
        if edges.mask == sharp { return PolySelector(kind: "sharp") }
        if edges.mask == (0..<edgeCount).map(isBoundary(edge:)) { return PolySelector(kind: "boundary") }
        return nil
    }

    /// Whole loops or rings, named by one edge each. Edges that are each their own loop gain nothing.
    private func fitChains(_ edges: PolySelection) -> PolySelector? {
        if let chains = representatives(edges, close: loops), chains.count < edges.count, let seed = seeds(.edge, chains) {
            return PolySelector(kind: "loop", of: [seed])
        }
        if let rungs = representatives(edges, close: rings), rungs.count < edges.count, let seed = seeds(.edge, rungs) {
            return PolySelector(kind: "ring", of: [seed])
        }
        return nil
    }

    /// The selection's bounds, widened halfway to the nearest element left out
    /// so small upstream changes stay on the right side of the box.
    private func fitBox(_ selection: PolySelection) -> PolySelector? {
        let element = selection.element
        var low = V3(repeating: .infinity), high = -low
        for i in selection.indices {
            let p = position(of: element, i)
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
        }
        var gap = Float.infinity
        for i in selection.mask.indices where !selection.mask[i] {
            let p = position(of: element, i), outside = pointwiseMax(pointwiseMax(low - p, p - high), .zero)
            gap = min(gap, outside.max())
        }
        guard gap > 0 else { return nil }
        let extent = bounds.high - bounds.low
        let pad = min(gap / 2, max(1e-4, 0.25 * max(extent.x, extent.y, extent.z)))
        return PolySelector(kind: "box", element: element, low: low - pad, high: high + pad)
    }
}
