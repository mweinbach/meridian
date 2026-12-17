import Foundation

extension FormRecipe {
    /// Mesh the recipe. `texture` finds the height maps its nodes name.
    public func build(texture: @escaping (String) -> Texture2D? = { _ in nil },
                      threads: Int = ProcessInfo.processInfo.activeProcessorCount) throws -> FormBuild {
        try build(texture: texture, threads: threads, shift: .zero)
    }

    /// Mesh the recipe with the grid set `shift` cells lower than it would be.
    func build(texture: @escaping (String) -> Texture2D? = { _ in nil }, threads: Int, shift: V3) throws -> FormBuild {
        let threads = max(1, min(64, threads))
        var ready = try prepared(texture, threads: threads)
        if ready.fixed {
            let guess = FormRecipe.predicted(ready.field, ready.bounds, detail: ready.detail, threads: threads)
            if guess.triangles > ready.budget + ready.budget / 2 {
                throw ModelingError("A detail of \(ready.detail) m needs about \(guess.triangles) triangles, over the budget of \(ready.budget). Use a coarser detail, or give only triangleBudget to have the detail chosen")
            }
        }
        var surface = FormSurface()
        let finds = thin ?? true
        var levels = finds ? FormThin.levels : 0
        /// Triangles the thin features took before the budget had them cut less finely.
        var wanted = 0
        /// Cells are to be halved, so the grid sits where no halved cell has a wall on the side of the form's box.
        var halving = false
        var attempt = 0
        while attempt < 12 {
            let spare = halving && levels > 0 ? FormGrid.spareForHalving : 2.5
            guard let grid = FormGrid(around: ready.bounds, cell: ready.detail, spare: spare, shift: shift) else { throw ModelingError("The form is too large for its detail") }
            surface = FormMesher(root: ready.field, grid: grid, threads: threads, wantsParts: !ready.parts.isEmpty, relaxes: true,
                                 tidies: tidy ?? true, probes: finds, levels: levels, asks: levels > 0 && !halving,
                                 plain: ready.plain, relief: ready.relief).surface()
            if surface.halves {
                halving = true
                continue
            }
            defer { attempt += 1 }
            let triangles = surface.indices.count / 3, fine = surface.thin.refinedTriangles
            if triangles <= ready.budget { break }
            // Thin features cut finer took most of the budget, or the cell size is not ours to change: halve them once less.
            if levels > 0, fine > 0, ready.fixed || fine > ready.budget / 2 {
                levels -= 1
                wanted = max(wanted, triangles)
                continue
            }
            guard !ready.fixed, attempt < 11 else {
                throw ModelingError("The form has \(triangles) triangles at a detail of \(ready.detail) m, over the budget of \(ready.budget). Use a coarser detail or a larger triangleBudget")
            }
            // The prediction ran short, as it can on a rough surface or one with thin features cut finer.
            // Coarsen by what the miss calls for.
            let detail = ready.detail * Float((Double(triangles) / Double(ready.budget)).squareRoot()) * 1.03
            let seed = FormRecipe(form: form, detail: detail, triangleBudget: ready.budget, lower: lower, upper: upper,
                                  sharpAngle: sharpAngle, seed: self.seed, thin: thin)
            ready = try seed.prepared(texture, threads: threads)
            ready.fixed = false
        }
        guard surface.indices.count / 3 <= ready.budget else {
            throw ModelingError("The form has \(surface.indices.count / 3) triangles at a detail of \(ready.detail) m, over the budget of \(ready.budget). Use a coarser detail or a larger triangleBudget")
        }
        guard !surface.indices.isEmpty || wanted == 0 else {
            throw ModelingError("The form is thinner than a cell of \(ready.detail) m, and meshing it finely enough to hold takes \(wanted) triangles, over the budget of \(ready.budget). Use a larger triangleBudget or a finer detail")
        }
        guard !surface.indices.isEmpty else {
            throw ModelingError("The form has no surface at a detail of \(ready.detail) m: it is empty, or thinner than \(finds ? "a quarter of " : "")a cell")
        }
        guard (0...FormRecipe.maximumTriangles).contains(minimumShell ?? 0) else {
            throw ModelingError("minimumShell is a triangle count within 0...\(FormRecipe.maximumTriangles)")
        }
        let pieces = surface.dropShells(under: minimumShell ?? 0)
        let shaded = FormShading.shade(surface, sharpAngle: ready.sharpAngle, threads: threads)
        guard shaded.vertices.count <= 8_388_608 else {
            throw ModelingError("The form has \(shaded.vertices.count) vertices, over the limit of 8388608. Use a coarser detail")
        }
        var low = V3(repeating: .infinity), high = -low
        for p in surface.positions { low = pointwiseMin(low, p); high = pointwiseMax(high, p) }
        let grid = FormGrid(around: ready.bounds, cell: ready.detail)!
        return FormBuild(parts: FormRecipe.split(shaded, surface.parts, ready.parts), detail: ready.detail,
                         cells: (0..<3).map { Int(grid.cells[$0]) }, surfaceCells: surface.cells,
                         vertices: shaded.vertices.count, triangles: surface.indices.count / 3, lower: low, upper: high,
                         shells: pieces.shells, droppedShells: pieces.dropped,
                         minimumQuality: FormTidy.worst(surface, threads: threads), thin: finds ? surface.thin : nil, unstitched: surface.unstitched)
    }

    /// One mesh per part that has triangles: untagged surface first, then the recipe's parts in order.
    private static func split(_ shaded: (vertices: [Vertex], indices: [UInt32]), _ owner: [Int32], _ parts: [FormPart]) -> [FormBuild.Part] {
        func material(_ part: FormPart?) -> Material {
            Material(color: part?.color ?? V3(repeating: 0.8), metallic: part?.metallic ?? 0, roughness: part?.roughness ?? 0.7)
        }
        guard !parts.isEmpty else {
            return [FormBuild.Part(name: "form", mesh: Mesh(vertices: shaded.vertices, indices: shaded.indices), material: material(nil))]
        }
        var result: [FormBuild.Part] = []
        var place = [UInt32](repeating: .max, count: shaded.vertices.count)
        for slot in -1..<parts.count {
            var vertices: [Vertex] = [], indices: [UInt32] = [], touched: [UInt32] = []
            for (t, part) in owner.enumerated() where Int(part) == slot || (slot < 0 && part < 0) {
                for corner in t * 3..<t * 3 + 3 {
                    let v = Int(shaded.indices[corner])
                    if place[v] == .max {
                        place[v] = UInt32(vertices.count)
                        vertices.append(shaded.vertices[v])
                        touched.append(UInt32(v))
                    }
                    indices.append(place[v])
                }
            }
            for v in touched { place[Int(v)] = .max }
            guard !indices.isEmpty else { continue }
            result.append(FormBuild.Part(name: slot < 0 ? "form" : parts[slot].name, mesh: Mesh(vertices: vertices, indices: indices),
                                         material: material(slot < 0 ? nil : parts[slot])))
        }
        return result
    }
}
