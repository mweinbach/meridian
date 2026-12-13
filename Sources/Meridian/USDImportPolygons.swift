import Foundation

extension USDImportPlan {
    /// With `polygons`, a mesh with creases or a subdivision scheme becomes a
    /// modelled shape over its OBJ: crease edits by edge index, then a
    /// subdivide edit. Returns the asset key the entity should draw.
    mutating func polygonShape(_ prim: USDPrim, key: String, geometry obj: String, bake: USDAffine) throws -> String {
        guard options.polygons else { return key }
        let scheme = source.value(prim, "subdivisionScheme")?.text ?? "catmullClark"
        let creaseIndices = source.value(prim, "creaseIndices")?.integers ?? []
        let corners = source.value(prim, "cornerIndices")?.integers ?? []
        let authoredLevels = source.number(prim, "meridian:subdivisionLevels")
        // Plain polygon meshes stay mesh assets; only subdivision data needs the modelling stack.
        guard !creaseIndices.isEmpty || scheme == "catmullClark" && (authoredLevels != nil || prim.attributes["subdivisionScheme"] != nil)
        else { return key }
        if scheme != "catmullClark" && scheme != "none" {
            report.warnings.append("\(prim.path): \(scheme) subdivision imported without subdivision")
        }
        let shapeKey = key + "_shape"
        let polygons = try PolyMesh(Mesh(obj: obj))
        var edits: [PolyEdit] = []
        let lengths = source.value(prim, "creaseLengths")?.integers ?? []
        let sharpness = source.value(prim, "creaseSharpnesses")?.numbers ?? []
        if !creaseIndices.isEmpty {
            let points = source.value(prim, "points")?.items.compactMap(\.v3) ?? []
            guard lengths.allSatisfy({ $0 >= 2 }), lengths.reduce(0, +) == creaseIndices.count,
                  sharpness.count == lengths.count || sharpness.count == creaseIndices.count - lengths.count,
                  creaseIndices.allSatisfy({ points.indices.contains($0) }) else {
                throw USDError("\(prim.path): invalid crease arrays")
            }
            let vertex = Self.weld(points.map { V3(bake.apply($0)) }, onto: polygons.positions)
            var edgeOf: [Int: Int] = [:]
            let n = polygons.vertexCount
            for e in 0..<polygons.edgeCount {
                let (a, b) = polygons.edgeVertices(e)
                edgeOf[min(a, b) * n + max(a, b)] = e
            }
            // One edit per distinct amount, in order of first appearance, so output is stable.
            var groups: [(amount: Float, edges: [Int])] = []
            var start = 0, edgeIndex = 0, missed = 0
            for (run, length) in lengths.enumerated() {
                for k in 0..<(length - 1) {
                    defer { edgeIndex += 1 }
                    let value = sharpness.count == lengths.count ? sharpness[run] : sharpness[edgeIndex]
                    let amount = Float(min(1, max(0, value / 10)))
                    guard amount > 0 else { continue }
                    guard let a = vertex[creaseIndices[start + k]], let b = vertex[creaseIndices[start + k + 1]],
                          let e = edgeOf[min(a, b) * n + max(a, b)] else { missed += 1; continue }
                    if let g = groups.firstIndex(where: { $0.amount == amount }) { groups[g].edges.append(e) } else { groups.append((amount, [e])) }
                }
                start += length
            }
            if missed > 0 { report.warnings.append("\(prim.path): \(missed) crease edges not found in the welded mesh") }
            guard groups.count <= PolyEdit.maximumStack - 1 else { throw USDError("\(prim.path): too many distinct crease sharpnesses") }
            edits = groups.map {
                PolyEdit(kind: "crease", select: PolySelector(kind: "index", element: .edge, indices: Array(Set($0.edges)).sorted()), amount: $0.amount)
            }
        }
        if !corners.isEmpty {
            report.warnings.append("\(prim.path): corner sharpness is implied by creases in Meridian; \(corners.count) authored corners ignored")
        }
        if scheme == "catmullClark" {
            let levels = authoredLevels.map { Int(min(6, max(1, $0.rounded()))) } ?? 2
            if authoredLevels == nil { report.warnings.append("\(prim.path): catmullClark limit surface approximated with 2 subdivision levels") }
            edits.append(PolyEdit(kind: "subdivide", count: levels))
        }
        let recipe = ShapeRecipe(kind: "mesh", edits: edits, source: key)
        if let existing = shapes.first(where: { $0.key == shapeKey }) {
            guard existing.recipe == recipe else { throw USDError("\(prim.path): two meshes share geometry but not subdivision") }
            return shapeKey
        }
        // Build now so a bad stack fails the import rather than the scene.
        _ = try recipe.polygons(source: Mesh(obj: obj))
        shapes.append((shapeKey, recipe))
        return shapeKey
    }

    /// The polygon vertex at each point, matched within a millionth of the extent.
    static func weld(_ points: [V3], onto positions: [V3]) -> [Int?] {
        guard let first = positions.first else { return points.map { _ in nil } }
        var low = first, high = first
        for p in positions { low = pointwiseMin(low, p); high = pointwiseMax(high, p) }
        let tolerance = max(1e-9, 1e-6 * (high - low).max()), cell = Double(tolerance) * 2
        func key(_ p: V3) -> SIMD3<Int64> {
            SIMD3(Int64((Double(p.x) / cell).rounded(.down)), Int64((Double(p.y) / cell).rounded(.down)),
                  Int64((Double(p.z) / cell).rounded(.down)))
        }
        var cells: [SIMD3<Int64>: [Int]] = [:]
        for (i, p) in positions.enumerated() { cells[key(p), default: []].append(i) }
        return points.map { p in
            let home = key(p)
            var best: (Int, Float)?
            for dx in -1...1 { for dy in -1...1 { for dz in -1...1 {
                for j in cells[home &+ SIMD3(Int64(dx), Int64(dy), Int64(dz))] ?? [] {
                    let d = length(positions[j] - p)
                    if d <= tolerance * 2, d < best?.1 ?? .infinity || d == best?.1 && j < best!.0 { best = (j, d) }
                }
            } } }
            return best?.0
        }
    }
}
