import Foundation

/// The `quadRemesh` stack entry: quad retopology as a step of a shape's stack.
/// `count` or `size` set the quads, `angle` the crease angle, `axis` the mirror
/// plane. `select` adds to it: selected edges are guide lines, selected faces or
/// vertices a region whose quads are `amount` times finer.
extension PolyEdit {
    static let quadRemeshParameters: [String: String] = [
        "count": "wanted quads, 6...120000", "size": "or the wanted quad edge in meters",
        "adaptive": "0...1, smaller quads where the surface bends, default 0",
        "sharp": "keep creases, marked sharp edges and part borders as edge lines, default true",
        "angle": "radians, 0.05...π: an edge bent more than this is a crease, default 40°",
        "axis": "x | y | z: keep one side of that plane and mirror it",
        "sides": "with axis: positive (default) or negative, the side kept; or average, which evens out a nearly symmetric sculpt first",
        "transfer": "carry the input's UVs, parts, sharp edges, creases and seams onto the quads, default false",
        "guides": "lines the quads run along: [{points: [[x,y,z],…], strength: 0...1}]",
        "density": "per vertex, 0.1...10: how many times finer the quads are there",
        "select": "edges to follow as guide lines, or faces or vertices where quads are finer",
        "amount": "how many times finer the quads are on selected faces or vertices, 0.1...10, default 2",
    ]

    /// The options the entry's own fields spell, before `select` adds to them.
    var quadRemeshOptions: QuadRemeshOptions {
        QuadRemeshOptions(quads: count, edgeLength: modifier.size, adaptive: modifier.adaptive ?? 0, sharp: modifier.sharp ?? true,
                          sharpAngle: angle ?? 40 * .pi / 180, symmetry: axis, symmetrySide: modifier.sides, guides: modifier.guides ?? [],
                          density: modifier.density ?? [], transfer: modifier.transfer ?? false)
    }

    func validateQuadRemesh() throws {
        do { try quadRemeshOptions.validate() } catch let error as ModelingError {
            // The stack's names for the two sizes, in place of the options' own.
            throw ModelingError(error.description.replacingOccurrences(of: "quads or edgeLength", with: "count or size")
                .replacingOccurrences(of: "edgeLength", with: "size").replacingOccurrences(of: "quads must", with: "count must")
                .replacingOccurrences(of: "sharpAngle", with: "angle").replacingOccurrences(of: "symmetrySide", with: "sides")
                .replacingOccurrences(of: "symmetry", with: "axis"))
        }
        if let amount, !(0.1...10).contains(amount) { throw ModelingError("quadRemesh amount must be 0.1...10") }
        guard amount == nil || select != nil else { throw ModelingError("quadRemesh amount needs a select of faces or vertices") }
    }
}

extension PolyMesh {
    func quadRemeshing(_ edit: PolyEdit, _ picked: PolySelection) throws -> PolyMesh {
        var options = edit.quadRemeshOptions
        if edit.select != nil, picked.element == .edge {
            guard edit.amount == nil else { throw ModelingError("quadRemesh amount goes with selected faces or vertices, not edges") }
            options.guides += try guideLines(along: picked.mask)
        } else if edit.select != nil {
            let chosen = converting(picked, to: .vertex).mask, finer = edit.amount ?? 2
            var density = options.density.isEmpty ? [Float](repeating: 1, count: vertexCount) : options.density
            guard density.count == vertexCount else {
                throw ModelingError("density needs one value per vertex: \(vertexCount), not \(density.count)")
            }
            for v in 0..<vertexCount where chosen[v] { density[v] = min(10, max(0.1, density[v] * finer)) }
            options.density = density
        }
        return try quadRemeshed(options)
    }

    /// Selected edges joined end to end into lines. A line stops where more or
    /// fewer than two selected edges meet, so a branch gives three lines.
    func guideLines(along edges: [Bool]) throws -> [QuadRemeshGuide] {
        var degree = [Int](repeating: 0, count: vertexCount)
        for e in 0..<edgeCount where edges[e] {
            let (a, b) = edgeVertices(e)
            degree[a] += 1
            degree[b] += 1
        }
        var used = [Bool](repeating: false, count: edgeCount), lines: [QuadRemeshGuide] = []
        func walk(from start: Int, along first: Int) {
            var points = [positions[start]], v = start, e = first
            while true {
                used[e] = true
                let (a, b) = edgeVertices(e)
                v = a == v ? b : a
                points.append(positions[v])
                guard degree[v] == 2, points.count < QuadRemeshOptions.guidePointLimit,
                      let next = vertexEdges(v).first(where: { edges[$0] && !used[$0] }) else { break }
                e = next
            }
            lines.append(QuadRemeshGuide(points: points))
        }
        // Lines with ends first, from their ends; what is left are closed loops.
        for v in 0..<vertexCount where degree[v] > 0 && degree[v] != 2 {
            for e in vertexEdges(v) where edges[e] && !used[e] { walk(from: v, along: e) }
        }
        for e in 0..<edgeCount where edges[e] && !used[e] { walk(from: edgeVertices(e).0, along: e) }
        guard lines.count <= QuadRemeshOptions.guideLimit else {
            throw ModelingError("The selected edges make \(lines.count) separate guide lines; at most \(QuadRemeshOptions.guideLimit) are followed")
        }
        return lines
    }
}
