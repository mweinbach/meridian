import Foundation

/// The wood of a growth: every branch a chain of tapered capsules, joined to
/// its children with a fillet, meshed by the form mesher as one closed solid.
enum GrowthWood {
    /// The wood as one field. `floor` is the least radius any branch is given,
    /// so the thinnest twig still spans a cell; `junction` is the fillet at
    /// each fork as a fraction of the child's radius.
    static func field(_ branches: [GrowthBranch], floor: Float, junction: Float) -> FormField {
        var children = [[Int]](repeating: [], count: branches.count), tops: [Int] = []
        for (i, b) in branches.enumerated() {
            if b.parent < 0 { tops.append(i) } else { children[b.parent].append(i) }
        }
        func tube(_ b: GrowthBranch) -> FormField {
            var pieces: [FormField] = []
            for i in 1..<b.points.count {
                pieces.append(FormCapsule(from: b.points[i - 1], to: b.points[i], radius: max(b.radii[i - 1], floor), radius2: max(b.radii[i], floor)))
            }
            return pieces.count == 1 ? pieces[0] : FormCombine(.union, pieces, blend: 0)
        }
        func node(_ i: Int) -> FormField {
            let own = tube(branches[i]), kids = children[i]
            guard !kids.isEmpty else { return own }
            let size = kids.reduce(Float(0)) { $0 + max(branches[$1].radii[0], floor) } / Float(kids.count)
            return FormCombine(.union, [own] + kids.map(node), blend: junction * size)
        }
        let stems = tops.map(node)
        guard stems.count > 1 else { return stems[0] }
        let size = tops.reduce(Float(0)) { $0 + max(branches[$1].radii[0], floor) } / Float(tops.count)
        return FormCombine(.union, stems, blend: junction * size)
    }

    /// The outside surface of the wood at a cell size: the needle pass run,
    /// and every piece but the largest left out, so the wood is one closed
    /// solid. Returns the welded surface and how many pieces were dropped.
    static func surface(_ field: FormField, detail: Float, threads: Int) throws -> (surface: FormSurface, dropped: Int) {
        guard let grid = FormGrid(around: field.bounds, cell: detail) else {
            throw ModelingError("The growth is too large for a detail of \(detail) m. Use a coarser detail or a smaller triangleBudget")
        }
        var surface = FormMesher(root: field, grid: grid, threads: threads, relaxes: true, tidies: true).surface()
        guard !surface.indices.isEmpty else { throw ModelingError("The growth has no wood at a detail of \(detail) m") }
        let pieces = surface.dropShells(under: Int.max / 2)
        return (surface, pieces.dropped)
    }

    /// Area of the wood's surface, from the branches alone, for choosing a detail.
    static func area(_ branches: [GrowthBranch], floor: Float) -> Float {
        var total: Float = 0
        for b in branches {
            for i in 1..<b.points.count {
                total += .pi * (max(b.radii[i - 1], floor) + max(b.radii[i], floor)) * (b.along[i] - b.along[i - 1])
            }
        }
        return total
    }
}
